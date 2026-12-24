import AVFoundation
import DesignSystem
import Domain
import Foundation
import ImageIO
import UniformTypeIdentifiers

@globalActor
actor MediaWork {
  static let shared = MediaWork()

  private let queue = DispatchSerialQueue(
    label: "app.twake.ios.chat.media-work", qos: .userInitiated)

  nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
}

enum MediaPreparer {
  struct Prepared: Sendable {
    let kind: OutgoingAttachment.Kind
    let fileURL: URL
    let mimeType: String?
    let size: Int?
    let isCopy: Bool
  }

  enum Refusal: Sendable, Equatable {
    case location
    case unsupported
    case noSpace
  }

  static let jpegQuality = 0.85

  private enum Content {
    case picture
    case video(UTType)
  }

  @concurrent
  static func prepare(
    _ file: URL, kind: OutgoingAttachment.Kind, mimeType: String?, size: Int?,
    quality: MediaQuality = .optimised, in directory: URL,
    progress: @escaping @Sendable (Double) -> Void = { _ in }
  ) async throws -> Prepared {
    let unchanged = Prepared(
      kind: kind, fileURL: file, mimeType: mimeType, size: size, isCopy: false)
    let content: Content
    switch kind {
    case .image:
      content = .picture
    case .video:
      content = .video(try videoType(of: file))
    case .file where isUnnamed(file, mimeType: mimeType):
      guard let found = sniff(file) else { return unchanged }
      content = found
    default:
      return unchanged
    }
    try Task.checkCancellation()
    let folder = try OutgoingFiles.newFolder(in: directory)
    var keepsFolder = false
    defer { if !keepsFolder { try? FileManager.default.removeItem(at: folder) } }
    let prepared: Prepared?
    switch content {
    case .picture:
      prepared = try await picture(file, in: folder, kind: kind, mimeType: mimeType)
    case .video(let type):
      prepared = try await video(file, type: type, in: folder, kind: kind, mimeType: mimeType)
    }
    try Task.checkCancellation()
    if quality == .optimised {
      let cleaned = prepared?.fileURL ?? file
      let smaller: Prepared?
      switch content {
      case .picture:
        do {
          smaller = try await smallerPicture(than: cleaned, in: directory)
        } catch {
          try Task.checkCancellation()
          if isOutOfSpace(error as NSError) { throw error }
          smaller = nil
        }
      case .video:
        smaller = try await smallerVideo(than: cleaned, in: directory, progress: progress)
      }
      if let smaller {
        if Task.isCancelled {
          try? FileManager.default.removeItem(at: smaller.fileURL.deletingLastPathComponent())
          throw CancellationError()
        }
        OutgoingFiles.protect(smaller.fileURL)
        return smaller
      }
      try Task.checkCancellation()
    }
    guard FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) else {
      throw CancellationError()
    }
    guard let prepared else { return unchanged }
    OutgoingFiles.protect(prepared.fileURL)
    keepsFolder = true
    return prepared
  }

  static func refusal(for error: any Error) -> Refusal {
    if isOutOfSpace(error as NSError) { return .noSpace }
    if case CleaningError.unsupported = error { return .unsupported }
    return .location
  }

  static func isOutOfSpace(_ error: NSError) -> Bool {
    switch (error.domain, error.code) {
    case (NSCocoaErrorDomain, NSFileWriteOutOfSpaceError),
      (NSPOSIXErrorDomain, Int(ENOSPC)),
      (AVFoundationErrorDomain, AVError.diskFull.rawValue):
      true
    default:
      (error.userInfo[NSUnderlyingErrorKey] as? NSError).map(isOutOfSpace) ?? false
    }
  }

  private static func isUnnamed(_ file: URL, mimeType: String?) -> Bool {
    mimeType == nil || mimeType == "application/octet-stream"
      || UTType(filenameExtension: file.pathExtension)?.isDynamic != false
  }

  private static func brand(of file: URL) -> (box: String, brand: String) {
    let handle = try? FileHandle(forReadingFrom: file)
    defer { try? handle?.close() }
    let head = [UInt8]((try? handle?.read(upToCount: 12)) ?? Data())
    guard head.count == 12 else { return ("", "") }
    return (
      String(decoding: head[4..<8], as: UTF8.self), String(decoding: head[8..<12], as: UTF8.self)
    )
  }

  private static func videoType(of file: URL) throws -> UTType {
    let (box, brand) = brand(of: file)
    guard ["ftyp", "moov", "mdat", "wide", "free", "skip", "pnot"].contains(box) else {
      throw CleaningError.unsupported
    }
    if box != "ftyp" || brand == "qt  " { return .quickTimeMovie }
    if brand.hasPrefix("3g") { return UTType("public.3gpp") ?? .mpeg4Movie }
    return .mpeg4Movie
  }

  private static func sniff(_ file: URL) -> Content? {
    let (box, brand) = brand(of: file)
    let stillBrands = ["heic", "heix", "mif1", "msf1", "hevc", "avif", "avis"]
    if !(box == "ftyp" && stillBrands.contains(brand)), let type = try? videoType(of: file) {
      return brand.hasPrefix("M4A") ? nil : .video(type)
    }
    guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
      CGImageSourceGetCount(source) > 0,
      let identifier = CGImageSourceGetType(source) as String?,
      UTType(identifier)?.conforms(to: .image) == true
    else { return nil }
    return .picture
  }

  static func name(_ file: URL, as type: UTType) -> String {
    let current = UTType(filenameExtension: file.pathExtension)
    if current == type { return file.lastPathComponent }
    let base =
      current?.isDynamic == false
      ? file.deletingPathExtension().lastPathComponent : file.lastPathComponent
    let suffix = type == .jpeg ? "jpg" : type.preferredFilenameExtension
    return "\(base).\(suffix ?? "bin")"
  }

  private static func video(
    _ file: URL, type: UTType, in folder: URL, kind: OutgoingAttachment.Kind, mimeType: String?
  ) async throws -> Prepared {
    let staging = folder.appending(path: "source")
    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: staging) }
    let input = staging.appending(path: "source.\(type.preferredFilenameExtension ?? "mov")")
    try FileManager.default.copyItem(at: file, to: input)
    let output = folder.appending(path: name(file, as: type))
    try await exportPicturesAndSound(of: input, to: output, as: AVFileType(type.identifier))
    let visual: OutgoingAttachment.Kind =
      if case .video = kind { kind } else { .video(width: nil, height: nil, duration: nil) }
    return Prepared(
      kind: visual, fileURL: output,
      mimeType: mimeType == nil || visual != kind ? type.preferredMIMEType : mimeType,
      size: fileSize(output), isCopy: true)
  }

  static func exportPicturesAndSound(
    of input: URL, to output: URL, as type: AVFileType
  ) async throws {
    let movie = AVMutableMovie(url: input)
    var pictures = 0
    var sounds = 0
    var duration = 0.0
    do {
      for track in try await movie.load(.tracks) {
        guard track.mediaType == .video || track.mediaType == .audio else {
          movie.removeTrack(track)
          continue
        }
        if track.mediaType == .video { pictures += 1 } else { sounds += 1 }
        duration = max(duration, try await track.load(.timeRange).end.seconds)
        track.metadata = []
      }
    } catch {
      try Task.checkCancellation()
      throw CleaningError.unsupported
    }
    guard pictures > 0 else { throw CleaningError.unsupported }
    movie.metadata = []
    for rebuilds in [false, true] {
      do {
        let asset = rebuilds ? try await composition(of: input) : movie
        try await passthrough(asset, to: output, as: type)
        if try await isComplete(output, sounds: sounds, duration: duration) { return }
      } catch {
        try Task.checkCancellation()
        if isOutOfSpace(error as NSError) { throw error }
      }
      try? FileManager.default.removeItem(at: output)
    }
    throw CleaningError.unsupported
  }

  static func composition(of input: URL) async throws -> AVAsset {
    let asset = AVURLAsset(url: input)
    let composition = AVMutableComposition()
    for track in try await asset.load(.tracks)
    where track.mediaType == .video || track.mediaType == .audio {
      guard
        let copy = composition.addMutableTrack(
          withMediaType: track.mediaType, preferredTrackID: kCMPersistentTrackID_Invalid)
      else { throw CleaningError.unsupported }
      let (range, transform) = try await track.load(.timeRange, .preferredTransform)
      try copy.insertTimeRange(range, of: track, at: range.start)
      copy.preferredTransform = transform
    }
    return composition
  }

  static func passthrough(_ asset: AVAsset, to output: URL, as type: AVFileType) async throws {
    guard
      let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough)
    else { throw CleaningError.unsupported }
    session.metadata = []
    try await session.export(to: output, as: type)
  }

  static func isComplete(_ file: URL, sounds: Int, duration: Double) async throws -> Bool {
    let asset = AVURLAsset(url: file)
    let pictures = try await asset.loadTracks(withMediaType: .video)
    let audio = try await asset.loadTracks(withMediaType: .audio)
    let length = try await asset.load(.duration).seconds
    return !pictures.isEmpty && audio.count == sounds
      && abs(length - duration) <= max(0.5, duration * 0.02)
  }

  @MediaWork
  private static func picture(
    _ file: URL, in folder: URL, kind: OutgoingAttachment.Kind, mimeType: String?
  ) throws -> Prepared? {
    guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
      CGImageSourceGetCount(source) > 0,
      let identifier = CGImageSourceGetType(source) as String?,
      let type = UTType(identifier)
    else { throw CleaningError.unreadable }
    let primary = CGImageSourceGetPrimaryImageIndex(source)
    let properties =
      CGImageSourceCopyPropertiesAtIndex(source, primary, nil) as? [CFString: Any] ?? [:]
    let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
    let target: UTType
    let data: Data
    if PictureCleaner.types.contains(type) {
      target = type
      data = try Data(contentsOf: file, options: .mappedIfSafe)
    } else {
      (target, data) = try converted(source, from: type, at: primary)
    }
    let output = folder.appending(path: name(file, as: target))
    try Data().write(to: output)
    let handle = try FileHandle(forWritingTo: output)
    defer { try? handle.close() }
    try PictureCleaner.clean(data, type: target, orientation: orientation, into: handle)
    try handle.close()
    var isImage = false
    if case .image = kind { isImage = true }
    if isImage, target == type,
      FileManager.default.contentsEqual(
        atPath: file.path(percentEncoded: false), andPath: output.path(percentEncoded: false))
    {
      return nil
    }
    let isSameType = isImage && target == type
    let pixels = isSameType ? nil : ImageDecoding.shownSize(of: output)
    return Prepared(
      kind: isSameType ? kind : .image(width: pixels?.width, height: pixels?.height),
      fileURL: output,
      mimeType: isSameType && mimeType != nil ? mimeType : target.preferredMIMEType,
      size: fileSize(output), isCopy: true)
  }

  private static func converted(_ source: CGImageSource, from type: UTType, at index: Int) throws
    -> (UTType, Data)
  {
    let container = CGImageSourceCopyProperties(source, nil) as? [CFString: Any] ?? [:]
    guard container[kCGImagePropertyHEICSDictionary] == nil else { throw CleaningError.unsupported }
    let target: UTType =
      try type == .bmp || hasTransparency(source, at: index) ? .png : .jpeg
    let data = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        data, target.identifier as CFString, 1, nil)
    else { throw CleaningError.unsupported }
    let options = [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary
    CGImageDestinationAddImageFromSource(destination, source, index, options)
    guard CGImageDestinationFinalize(destination) else { throw CleaningError.unsupported }
    return (target, data as Data)
  }

  static func hasTransparency(_ source: CGImageSource, at index: Int) throws -> Bool {
    guard let image = CGImageSourceCreateImageAtIndex(source, index, nil) else {
      throw CleaningError.unsupported
    }
    switch image.alphaInfo {
    case .none, .noneSkipFirst, .noneSkipLast: return false
    default: break
    }
    try Task.checkCancellation()
    let width = image.width
    let height = image.height
    guard
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)
    else { throw CleaningError.unsupported }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let pixels = context.data else { throw CleaningError.unsupported }
    return UnsafeRawBufferPointer(start: pixels, count: width * height).contains { $0 < 255 }
  }

  static func fileSize(_ file: URL) -> Int? {
    (try? FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))[.size])
      as? Int
  }
}
