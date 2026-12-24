import AVFoundation
import Domain
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

enum MediaQuality: Sendable, CaseIterable {
  case optimised
  case original
}

extension MediaPreparer {
  static let longestPhotoSide = 4096
  static let narrowestShrunkPhotoSide = 1280
  static let longestVideoSides = (long: 1920, short: 1080)
  static let lowVideoBitRate = 8_000_000.0
  private static let interruptedAttempts = 3

  struct VideoFacts: Sendable {
    let width: Int
    let height: Int
    let duration: Double
    let bytes: Int
    let sounds: Int

    var needsEncoding: Bool {
      let fits =
        max(width, height) <= longestVideoSides.long
        && min(width, height) <= longestVideoSides.short
      return !fits || (duration > 0 && Double(bytes) * 8 / duration > lowVideoBitRate)
    }
  }

  static func shrinksPicture(width: Int, height: Int) -> Bool {
    let longest = max(width, height)
    return longest > longestPhotoSide
      && min(width, height) * longestPhotoSide >= narrowestShrunkPhotoSide * longest
  }

  static func estimatedPictureSize(bytes: Int, width: Int, height: Int) -> Int {
    let longest = max(width, height)
    guard shrinksPicture(width: width, height: height) else { return bytes }
    let ratio = Double(longestPhotoSide) / Double(longest)
    return Int(Double(bytes) * ratio * ratio)
  }

  static func estimatedSize(
    of file: URL, kind: OutgoingAttachment.Kind, size: Int?
  ) async -> Int? {
    guard let size = size ?? fileSize(file) else { return nil }
    switch kind {
    case .image:
      guard let pixels = ImageDecoding.shownSize(of: file) else { return size }
      return estimatedPictureSize(bytes: size, width: pixels.width, height: pixels.height)
    case .video:
      guard let facts = try? await videoFacts(of: file), facts.needsEncoding,
        let session = encoder(for: AVURLAsset(url: file)),
        let range = try? await AVURLAsset(url: file).load(.duration)
      else { return size }
      session.timeRange = CMTimeRange(start: .zero, duration: range)
      guard let estimate = try? await session.estimatedOutputFileLengthInBytes, estimate > 0
      else { return size }
      return min(size, Int(estimate))
    default:
      return size
    }
  }

  static func videoFacts(of file: URL) async throws -> VideoFacts {
    let asset = AVURLAsset(url: file)
    guard let picture = try await asset.loadTracks(withMediaType: .video).first else {
      throw CleaningError.unsupported
    }
    let (natural, transform) = try await picture.load(.naturalSize, .preferredTransform)
    let shown = natural.applying(transform)
    var sounds = 0
    for track in try await asset.loadTracks(withMediaType: .audio)
    where try await track.load(.isEnabled) {
      sounds += 1
    }
    return VideoFacts(
      width: Int(abs(shown.width).rounded()), height: Int(abs(shown.height).rounded()),
      duration: try await asset.load(.duration).seconds, bytes: fileSize(file) ?? 0,
      sounds: sounds)
  }

  @MediaWork
  static func smallerPicture(
    than file: URL, in directory: URL
  ) throws -> Prepared? {
    guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
      CGImageSourceGetCount(source) == 1,
      let identifier = CGImageSourceGetType(source) as String?,
      let type = UTType(identifier), type != .gif,
      let shown = ImageDecoding.shownSize(of: file),
      shrinksPicture(width: shown.width, height: shown.height)
    else { return nil }
    let target: UTType =
      try type == .png || hasTransparency(source, at: 0) ? .png : .jpeg
    try Task.checkCancellation()
    let thumbnail =
      [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: longestPhotoSide,
        kCGImageSourceDecodeRequest: kCGImageSourceDecodeToSDR,
      ] as [CFString: Any]
    let data = NSMutableData()
    guard
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnail as CFDictionary),
      let destination = CGImageDestinationCreateWithData(
        data, target.identifier as CFString, 1, nil)
    else { return nil }
    let options = [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary
    CGImageDestinationAddImage(destination, image, options)
    guard CGImageDestinationFinalize(destination) else { return nil }
    let folder = try OutgoingFiles.newFolder(in: directory)
    var keepsFolder = false
    defer { if !keepsFolder { try? FileManager.default.removeItem(at: folder) } }
    let output = folder.appending(path: name(file, as: target))
    try Data().write(to: output)
    let handle = try FileHandle(forWritingTo: output)
    defer { try? handle.close() }
    try PictureCleaner.clean(data as Data, type: target, orientation: 1, into: handle)
    try handle.close()
    guard let written = fileSize(output), let before = fileSize(file), written < before else {
      return nil
    }
    let pixels = ImageDecoding.shownSize(of: output)
    keepsFolder = true
    return Prepared(
      kind: .image(width: pixels?.width, height: pixels?.height), fileURL: output,
      mimeType: target.preferredMIMEType, size: written, isCopy: true)
  }

  static func smallerVideo(
    than file: URL, in directory: URL, progress: @escaping @Sendable (Double) -> Void
  ) async throws -> Prepared? {
    guard let facts = try? await videoFacts(of: file), facts.needsEncoding else { return nil }
    let folder = try OutgoingFiles.newFolder(in: directory)
    var keepsFolder = false
    defer { if !keepsFolder { try? FileManager.default.removeItem(at: folder) } }
    let encoded = folder.appending(path: "\(UUID().uuidString).mp4")
    let output = folder.appending(path: name(file, as: .mpeg4Movie))
    do {
      try await encodeResumingAfterBackground(file, to: encoded, progress: progress)
      guard try await isFaithful(encoded, to: facts) else { return nil }
      try await exportPicturesAndSound(of: encoded, to: output, as: .mp4)
    } catch {
      try Task.checkCancellation()
      if error is CancellationError || isOutOfSpace(error as NSError) { throw error }
      return nil
    }
    try? FileManager.default.removeItem(at: encoded)
    guard let written = fileSize(output), written < facts.bytes else { return nil }
    keepsFolder = true
    return Prepared(
      kind: .video(width: nil, height: nil, duration: nil), fileURL: output,
      mimeType: UTType.mpeg4Movie.preferredMIMEType, size: written, isCopy: true)
  }

  private static func isFaithful(_ file: URL, to source: VideoFacts) async throws -> Bool {
    let result = try await videoFacts(of: file)
    let tracks = try await AVURLAsset(url: file).loadTracks(withMediaType: .video)
    guard let picture = tracks.first else { return false }
    let formats = try await picture.load(.formatDescriptions)
    let isH264 = formats.allSatisfy { $0.mediaSubType == .h264 }
    let ratio = Double(result.width) / Double(max(1, result.height))
    let wanted = Double(source.width) / Double(max(1, source.height))
    return isH264 && result.sounds == source.sounds
      && max(result.width, result.height) <= longestVideoSides.long
      && min(result.width, result.height) <= longestVideoSides.short
      && abs(ratio - wanted) <= wanted * 0.05
      && abs(result.duration - source.duration) <= max(0.5, source.duration * 0.02)
  }

  private static func encoder(for asset: AVAsset) -> AVAssetExportSession? {
    let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset1920x1080)
    session?.metadata = []
    session?.metadataItemFilter = .forSharing()
    session?.shouldOptimizeForNetworkUse = true
    return session
  }

  private static func encodeResumingAfterBackground(
    _ file: URL, to output: URL, progress: @escaping @Sendable (Double) -> Void
  ) async throws {
    for attempt in 1... {
      do {
        try await encodeWhileFolderExists(file, to: output, progress: progress)
        return
      } catch let error as AVError
        where error.code == .operationInterrupted && attempt < interruptedAttempts
      {
        try? FileManager.default.removeItem(at: output)
        while await UIApplication.shared.applicationState == .background {
          try await Task.sleep(for: .milliseconds(500))
        }
      }
    }
  }

  private static func encodeWhileFolderExists(
    _ file: URL, to output: URL, progress: @escaping @Sendable (Double) -> Void
  ) async throws {
    let folder = output.deletingLastPathComponent().path(percentEncoded: false)
    progress(0)
    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask {
        while FileManager.default.fileExists(atPath: folder) {
          try await Task.sleep(for: .milliseconds(200))
        }
        throw CancellationError()
      }
      group.addTask { try await encode(file, to: output, progress: progress) }
      defer { group.cancelAll() }
      try await group.next()
    }
  }

  private static func encode(
    _ file: URL, to output: URL, progress: @escaping @Sendable (Double) -> Void
  ) async throws {
    guard let session = encoder(for: AVURLAsset(url: file)) else {
      throw CleaningError.unsupported
    }
    let states = session.states(updateInterval: 0.2)
    async let reported: Void = report(states, to: progress)
    try await session.export(to: output, as: .mp4)
    await reported
  }

  private static func report<States: AsyncSequence & Sendable>(
    _ states: States, to progress: @Sendable (Double) -> Void
  ) async where States.Element == AVAssetExportSession.State, States.Failure == Never {
    for await state in states {
      if case .exporting(let exported) = state { progress(exported.fractionCompleted) }
    }
  }
}
