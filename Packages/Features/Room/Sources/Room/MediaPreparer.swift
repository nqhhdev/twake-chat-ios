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

  static let jpegQuality = 0.85

  @concurrent
  static func prepare(
    _ file: URL, kind: OutgoingAttachment.Kind, mimeType: String?, size: Int?,
    in directory: URL
  ) async throws -> Prepared {
    let unchanged = Prepared(
      kind: kind, fileURL: file, mimeType: mimeType, size: size, isCopy: false)
    switch kind {
    case .image, .video: break
    default: return unchanged
    }
    try Task.checkCancellation()
    let folder = try OutgoingFiles.newFolder(in: directory)
    var keepsFolder = false
    defer { if !keepsFolder { try? FileManager.default.removeItem(at: folder) } }
    let prepared: Prepared?
    if case .video = kind {
      prepared = try await video(file, kind: kind, mimeType: mimeType, in: folder)
    } else {
      prepared = try await picture(file, kind: kind, mimeType: mimeType, in: folder)
    }
    try Task.checkCancellation()
    guard let prepared else { return unchanged }
    OutgoingFiles.protect(prepared.fileURL)
    keepsFolder = true
    return prepared
  }

  private static func video(
    _ file: URL, kind: OutgoingAttachment.Kind, mimeType: String?, in folder: URL
  ) async throws -> Prepared? {
    let copy = folder.appending(path: file.lastPathComponent)
    try FileManager.default.copyItem(at: file, to: copy)
    let changed = try await removeVideoLocation(in: copy)
    let asset = AVURLAsset(url: copy)
    for format in try await asset.load(.availableMetadataFormats) {
      for item in try await asset.loadMetadata(for: format) {
        let name = "\(item.identifier?.rawValue ?? "") \(item.commonKey?.rawValue ?? "")"
        let lowered = name.lowercased()
        if lowered.contains("location") || lowered.contains("xyz") || lowered.contains("loci") {
          throw MediaEditError.unreadable
        }
      }
    }
    guard changed else { return nil }
    return Prepared(
      kind: kind, fileURL: copy, mimeType: mimeType, size: fileSize(copy), isCopy: true)
  }

  @MediaWork
  private static func removeVideoLocation(in file: URL) throws -> Bool {
    try edit(file, with: VideoLocation.remove)
  }

  @MediaWork
  private static func picture(
    _ file: URL, kind: OutgoingAttachment.Kind, mimeType: String?, in folder: URL
  ) throws -> Prepared? {
    guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
      CGImageSourceGetCount(source) > 0,
      let identifier = CGImageSourceGetType(source) as String?,
      let type = UTType(identifier)
    else { throw MediaEditError.unreadable }
    let edit: ((FilePatcher) throws -> Void)?
    switch type {
    case .jpeg: edit = JpegLocation.remove
    case .png: edit = PngLocation.remove
    case .webP: edit = WebPLocation.remove
    case .gif: edit = GifLocation.remove
    case .tiff:
      edit = { try TiffEditor.removeLocation(in: $0, base: 0, length: $0.length) }
    case .bmp: edit = nil
    default:
      return try jpeg(from: source, named: file, in: folder)
    }
    let copy = folder.appending(path: file.lastPathComponent)
    try FileManager.default.copyItem(at: file, to: copy)
    let changed = try edit.map { try Self.edit(copy, with: $0) } ?? false
    try verify(copy)
    guard changed else { return nil }
    return Prepared(
      kind: kind, fileURL: copy, mimeType: mimeType, size: fileSize(copy), isCopy: true)
  }

  private static func jpeg(from source: CGImageSource, named file: URL, in folder: URL) throws
    -> Prepared
  {
    let primary = CGImageSourceGetPrimaryImageIndex(source)
    let container =
      CGImageSourceCopyProperties(source, nil) as? [CFString: Any] ?? [:]
    guard container[kCGImagePropertyHEICSDictionary] == nil else {
      throw MediaEditError.unreadable
    }
    let base = file.deletingPathExtension().lastPathComponent
    let output = folder.appending(path: "\(base.isEmpty ? "photo" : base).jpg")
    guard
      let destination = CGImageDestinationCreateWithURL(
        output as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
    else { throw MediaEditError.unreadable }
    let options: [CFString: Any] = [
      kCGImageDestinationLossyCompressionQuality: jpegQuality,
      kCGImagePropertyGPSDictionary: kCFNull as Any,
      kCGImagePropertyIPTCDictionary: kCFNull as Any,
    ]
    CGImageDestinationAddImageFromSource(destination, source, primary, options as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw MediaEditError.unreadable }
    _ = try edit(output, with: JpegLocation.remove)
    try verify(output)
    let pixels = ImageDecoding.shownSize(of: output)
    return Prepared(
      kind: .image(width: pixels?.width, height: pixels?.height), fileURL: output,
      mimeType: UTType.jpeg.preferredMIMEType, size: fileSize(output), isCopy: true)
  }

  private static func edit(_ file: URL, with change: (FilePatcher) throws -> Void) throws -> Bool {
    let patcher = try FilePatcher(url: file)
    try change(patcher)
    return patcher.changed
  }

  private static func verify(_ file: URL) throws {
    guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else {
      throw MediaEditError.unreadable
    }
    for index in 0..<min(CGImageSourceGetCount(source), 16) {
      try Task.checkCancellation()
      if PictureMetadata.hasLocation(source, at: index) { throw MediaEditError.unreadable }
    }
  }

  private static func fileSize(_ file: URL) -> Int? {
    (try? FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))[.size])
      as? Int
  }
}

enum PictureMetadata {
  private static var iptcKeys: [CFString] {
    [
      kCGImagePropertyIPTCCity, kCGImagePropertyIPTCSubLocation,
      kCGImagePropertyIPTCProvinceState, kCGImagePropertyIPTCCountryPrimaryLocationCode,
      kCGImagePropertyIPTCCountryPrimaryLocationName, kCGImagePropertyIPTCContentLocationCode,
      kCGImagePropertyIPTCContentLocationName,
    ]
  }
  private static let xmpNames: Set = [
    "City", "State", "Country", "CountryCode", "Location", "LocationCreated", "LocationShown",
    "ProvinceState", "Sublocation",
  ]

  static func hasLocation(_ source: CGImageSource, at index: Int) -> Bool {
    let properties =
      CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
    if let gps = properties[kCGImagePropertyGPSDictionary] as? [CFString: Any], !gps.isEmpty {
      return true
    }
    let iptc = properties[kCGImagePropertyIPTCDictionary] as? [CFString: Any] ?? [:]
    if iptcKeys.contains(where: { iptc[$0] != nil }) { return true }
    guard let metadata = CGImageSourceCopyMetadataAtIndex(source, index, nil) else { return false }
    var found = false
    CGImageMetadataEnumerateTagsUsingBlock(metadata, nil, nil) { _, tag in
      let name = CGImageMetadataTagCopyName(tag) as String? ?? ""
      if name.hasPrefix("GPS") || xmpNames.contains(name) { found = true }
      return !found
    }
    return found
  }
}
