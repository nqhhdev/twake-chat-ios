import AVFoundation
import DesignSystem
import Domain
import Foundation
import ImageIO
import RoomTestSupport
import Testing
import UIKit
import UniformTypeIdentifiers

@testable import Room

struct MediaPreparerTests {
  private let account = OutgoingFiles.directory(for: "prepare-\(UUID().uuidString)")
  private let image = OutgoingAttachment.Kind.image(width: nil, height: nil)
  private let video = OutgoingAttachment.Kind.video(width: nil, height: nil, duration: nil)

  private func prepare(_ url: URL, kind: OutgoingAttachment.Kind) async throws
    -> MediaPreparer.Prepared
  {
    try await MediaPreparer.prepare(url, kind: kind, mimeType: nil, size: nil, in: account)
  }

  private func expectNoPlace(_ url: URL, sourceLocation: SourceLocation = #_sourceLocation) throws {
    let data = try Data(contentsOf: url)
    for text in [TestMedia.place, TestMedia.coordinates, "GPSL"] {
      #expect(data.range(of: Data(text.utf8)) == nil, "\(text)", sourceLocation: sourceLocation)
    }
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      CGImageSourceGetCount(source) > 0
    else { return }
    let read = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    #expect(read?[kCGImagePropertyGPSDictionary] == nil, sourceLocation: sourceLocation)
    #expect(read?[kCGImagePropertyIPTCDictionary] == nil, sourceLocation: sourceLocation)
  }

  private func properties(_ url: URL) throws -> [CFString: Any] {
    let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
    return try #require(
      CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
  }

  private func frames(_ url: URL) throws -> [Data] {
    let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
    return try (0..<CGImageSourceGetCount(source)).map {
      let decoded = try #require(CGImageSourceCreateImageAtIndex(source, $0, nil))
      return try #require(decoded.dataProvider?.data) as Data
    }
  }

  private func pngChunks(_ data: Data) -> [String] {
    var position = 8
    var types: [String] = []
    while position + 12 <= data.count {
      let count = data[position..<position + 4].reduce(0) { $0 << 8 | Int($1) }
      types.append(String(decoding: data[position + 4..<position + 8], as: UTF8.self))
      position += count + 12
    }
    return types
  }

  private func samples(_ url: URL) async throws -> [[Data]] {
    let asset = AVURLAsset(url: url)
    var all: [[Data]] = []
    for type in [AVMediaType.video, .audio] {
      let track = try #require(try await asset.loadTracks(withMediaType: type).first)
      let reader = try AVAssetReader(asset: asset)
      let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
      reader.add(output)
      #expect(reader.startReading())
      var read: [Data] = []
      while let sample = output.copyNextSampleBuffer() {
        read.append(Data("\(CMSampleBufferGetPresentationTimeStamp(sample).seconds)".utf8))
        if let block = CMSampleBufferGetDataBuffer(sample) { read.append(try block.dataBytes()) }
      }
      #expect(!read.isEmpty)
      all.append(read)
    }
    return all
  }

  private func leftovers() -> [String] {
    (try? FileManager.default.contentsOfDirectory(
      atPath: account.path(percentEncoded: false))) ?? []
  }

  private func marked(_ format: String) throws -> Data {
    switch format {
    case "jpg": try TestMedia.markedJpeg()
    case "png": try TestMedia.markedPng()
    case "tiff": try TestMedia.markedTiff()
    case "gif": try TestMedia.markedGif()
    case "webp": try TestMedia.markedWebP(animated: false)
    default: try TestMedia.markedWebP(animated: true)
    }
  }

  @Test(arguments: ["jpg", "png", "tiff", "gif", "webp", "animated.webp"])
  func onlyWhatThePictureNeedsIsSent(format: String) async throws {
    let data = try marked(format)
    let original = try TestMedia.file(data, named: "picture.\(format)")
    #expect(data.range(of: Data(TestMedia.place.utf8)) != nil)

    let ready = try await prepare(original, kind: image)

    #expect(ready.fileURL.lastPathComponent == "picture.\(format)")
    try expectNoPlace(ready.fileURL)
    #expect(ready.size == (try Data(contentsOf: ready.fileURL)).count)
    #expect(try frames(ready.fileURL) == frames(original))
    if format != "webp", format != "animated.webp", format != "gif" {
      #expect(try properties(ready.fileURL)[kCGImagePropertyOrientation] as? Int == 6)
    }
    if format == "png" {
      let needed: Set = ["IHDR", "eXIf", "iCCP", "sRGB", "PLTE", "IDAT", "IEND"]
      #expect(Set(pngChunks(try Data(contentsOf: ready.fileURL))).isSubset(of: needed))
    }
  }

  @Test(arguments: [true, false])
  func aHeicBecomesAJpegWithItsOrientationAndColour(located: Bool) async throws {
    let data = try (located ? HeicFixture.located : .plain).data()
    let original = try TestMedia.file(data, named: "IMG_1.heic")

    let ready = try await prepare(original, kind: image)

    #expect(ready.fileURL.lastPathComponent == "IMG_1.jpg")
    #expect(ready.mimeType == "image/jpeg")
    #expect(ready.size == (try Data(contentsOf: ready.fileURL)).count)
    #expect(ready.kind == .image(width: 32, height: 64))
    try expectNoPlace(ready.fileURL)
    let read = try properties(ready.fileURL)
    #expect(read[kCGImagePropertyOrientation] as? Int == 6)
    #expect((read[kCGImagePropertyProfileName] as? String)?.contains("P3") == true)
  }

  @Test func aTransparentHeicBecomesAPng() async throws {
    let original = try TestMedia.file(HeicFixture.transparent.data(), named: "cut.heic")
    let ready = try await prepare(original, kind: image)
    #expect(ready.fileURL.lastPathComponent == "cut.png")
    #expect(ready.mimeType == "image/png")
    let source = try #require(CGImageSourceCreateWithURL(ready.fileURL as CFURL, nil))
    let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(decoded.alphaInfo != .noneSkipLast && decoded.alphaInfo != .none)
  }

  @Test func aLargeHeicKeepsItsFullSize() async throws {
    let data = try HeicFixture.large.data()
    let file = try TestMedia.file(data, named: "big.heic")
    let ready = try await MediaPreparer.prepare(
      file, kind: image, mimeType: nil, size: nil, quality: .original, in: account)
    #expect(ready.kind == .image(width: 8064, height: 6048))
    try expectNoPlace(ready.fileURL)
    let optimised = try await prepare(file, kind: image)
    #expect(optimised.kind == .image(width: 4096, height: 3072))
    try expectNoPlace(optimised.fileURL)
  }

  @Test func aDocumentStaysAsItIs() async throws {
    let data = try TestMedia.markedJpeg()
    let original = try TestMedia.file(data, named: "scan.jpg")
    let ready = try await MediaPreparer.prepare(
      original, kind: .file, mimeType: "image/jpeg", size: nil, in: account)
    #expect(ready.fileURL == original)
    #expect(try Data(contentsOf: original) == data)
    let pdf = try TestMedia.file(Data("%PDF-1.7".utf8), named: "a.pdf")
    let kept = try await MediaPreparer.prepare(
      pdf, kind: .file, mimeType: "application/octet-stream", size: nil, in: account)
    #expect(kept.fileURL == pdf)
  }

  @Test(arguments: ["photo", "IMG_3.jpg"])
  func aPictureWithoutNameOrTypeIsStillCleaned(name: String) async throws {
    let original = try TestMedia.file(TestMedia.markedJpeg(), named: name)
    let ready = try await MediaPreparer.prepare(
      original, kind: .file, mimeType: "application/octet-stream", size: nil, in: account)
    #expect(ready.kind == .image(width: 4, height: 8))
    #expect(ready.mimeType == "image/jpeg")
    #expect(ready.fileURL.lastPathComponent == (name == "photo" ? "photo.jpg" : name))
    try expectNoPlace(ready.fileURL)
  }

  @Test func aVideoWithoutANameIsStillCleaned() async throws {
    let source = try await TestMedia.video(.mov, marked: true)
    let original = try TestMedia.file(Data(contentsOf: source), named: "clip")
    let ready = try await prepare(original, kind: .file)
    #expect(ready.kind == .video(width: nil, height: nil, duration: nil))
    #expect(ready.fileURL.lastPathComponent == "clip.mov")
    try expectNoPlace(ready.fileURL)
  }

  @Test(arguments: [AVFileType.mov, .mp4], [nil, "sbtl", "text", "camm"])
  func onlyThePictureAndSoundOfAVideoAreSent(type: AVFileType, handler: String?) async throws {
    let original = try await TestMedia.video(type, marked: true, handler: handler)
    #expect(try Data(contentsOf: original).range(of: Data(TestMedia.place.utf8)) != nil)

    let ready = try await prepare(original, kind: video)

    #expect(ready.fileURL.lastPathComponent == original.lastPathComponent)
    try expectNoPlace(ready.fileURL)
    let asset = AVURLAsset(url: ready.fileURL)
    #expect(try await asset.load(.metadata).isEmpty)
    let kinds = try await asset.load(.tracks).map(\.mediaType)
    #expect(Set(kinds) == [.video, .audio])
    #expect(kinds.count == 2)
    let source = AVURLAsset(url: original)
    let before = try #require(try await source.loadTracks(withMediaType: .video).first)
    let after = try #require(try await asset.loadTracks(withMediaType: .video).first)
    #expect(
      try await after.load(.preferredTransform) == before.load(.preferredTransform))
    #expect(try await samples(ready.fileURL) == samples(original))
  }

  @Test func aSlowedVideoKeepsItsPictureAndDurationOrIsRefused() async throws {
    let source = try await TestMedia.video(.mov, marked: true)
    let original = try await TestMedia.slowed(source, by: 2)
    do {
      let ready = try await prepare(original, kind: video)
      #expect(try await MediaPreparer.isComplete(ready.fileURL, sounds: 1, duration: 2))
      try expectNoPlace(ready.fileURL)
    } catch CleaningError.unsupported {
      #expect(leftovers().count <= 1)
    }
  }

  @Test func anExportWithoutTracksIsNotAccepted() async throws {
    let empty = try TestMedia.folder().appending(path: "empty.mov")
    try AVMutableMovie().writeHeader(
      to: empty, fileType: .mov, options: .addMovieHeaderToDestination)
    let accepted = try? await MediaPreparer.isComplete(empty, sounds: 0, duration: 0)
    #expect(accepted != true)
  }

  @Test func aVideoNamedLikeTheTemporaryInputIsSent() async throws {
    let source = try await TestMedia.video(.mov, marked: true)
    let original = try TestMedia.file(Data(contentsOf: source), named: "source.mov")
    let ready = try await prepare(original, kind: video)
    #expect(ready.fileURL.lastPathComponent == "source.mov")
    try expectNoPlace(ready.fileURL)
  }

  @Test func aCompositionCarriesNoPlace() async throws {
    let original = try await TestMedia.video(.mov, marked: true)
    let output = try TestMedia.folder().appending(path: "rebuilt.mov")
    try await MediaPreparer.passthrough(
      MediaPreparer.composition(of: original), to: output, as: .mov)
    #expect(try await MediaPreparer.isComplete(output, sounds: 1, duration: 1))
    try expectNoPlace(output)
  }

  @Test(arguments: ["broken.jpg", "clip.mkv"])
  func whatCannotBeCleanedThrowsAndLeavesNothing(name: String) async throws {
    let original = try TestMedia.file(Data([0xFF, 0xD8, 0xFF, 0xE1, 0xFF, 0xFF, 1]), named: name)
    let kind = name.hasSuffix("mkv") ? video : image
    await #expect(throws: (any Error).self) { try await prepare(original, kind: kind) }
    #expect(leftovers().isEmpty)
  }

  @Test func eachFailureHasItsOwnReason() {
    let full = CocoaError(.fileWriteOutOfSpace)
    #expect(MediaPreparer.refusal(for: full) == .noSpace)
    #expect(MediaPreparer.refusal(for: POSIXError(.ENOSPC)) == .noSpace)
    #expect(MediaPreparer.refusal(for: CleaningError.unsupported) == .unsupported)
    #expect(MediaPreparer.refusal(for: CleaningError.unreadable) == .location)
  }

  @Test func cancellingLeavesNoCopy() async throws {
    let original = try TestMedia.file(TestMedia.markedJpeg(), named: "a.jpg")
    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await prepare(original, kind: image)
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(leftovers().isEmpty)
  }

  @Test func signOutRemovesTheCopiesAndNothingIsCreatedAfterIt() async throws {
    let staging = account.appending(path: "staging-under-test")
    let elsewhere = OutgoingFiles.directory(for: "staged-\(UUID().uuidString)")
    _ = try OutgoingFiles.newFolder(in: account)
    _ = try OutgoingFiles.newFolder(in: elsewhere)

    OutgoingFiles.close(account, staging: elsewhere)

    #expect(!FileManager.default.fileExists(atPath: account.path(percentEncoded: false)))
    #expect(!FileManager.default.fileExists(atPath: elsewhere.path(percentEncoded: false)))
    #expect(!FileManager.default.fileExists(atPath: staging.path(percentEncoded: false)))
    let original = try TestMedia.file(TestMedia.markedJpeg(), named: "a.jpg")
    #expect(AttachmentLoader.load(document: original, in: account) == nil)
    let loaded = await AttachmentLoader.load(
      types: [.jpeg], in: account, movieFile: { nil }, imageFile: { original })
    #expect(loaded == nil)
    await #expect(throws: (any Error).self) { try await prepare(original, kind: image) }
    #expect(!FileManager.default.fileExists(atPath: account.path(percentEncoded: false)))

    OutgoingFiles.open(account)
    #expect(AttachmentLoader.load(document: original, in: account) != nil)
  }

  @Test func anAvatarCarriesNoPlace() throws {
    let prepared = try #require(PreparedPicture.prepare(try TestMedia.markedJpeg()))
    try expectNoPlace(TestMedia.file(prepared.jpeg, named: "avatar.jpg"))
  }
}

@MainActor
struct LocationLeakTests {
  private func room(_ repository: FakeTimelineRepository) -> RoomViewModel {
    RoomViewModel(
      roomId: "!r", roomName: "Team", repository: repository, media: FakeMediaRepository())
  }

  private func sent(_ repository: FakeTimelineRepository) -> [OutgoingAttachment] {
    repository.calls.compactMap { call in
      if case .attachment(let attachment) = call { attachment } else { nil }
    }
  }

  @Test func aPickedHeicPhotoIsSentAsAJpegWithoutItsPlace() async throws {
    let source = try TestMedia.file(HeicFixture.located.data(), named: "IMG_2.heic")
    let repository = FakeTimelineRepository()
    let room = room(repository)
    var sentType: String?
    var sentPlace = true
    repository.beforeAttachmentSent = { @MainActor in
      guard case .attachment(let sent) = repository.calls.last,
        let read = CGImageSourceCreateWithURL(sent.fileURL as CFURL, nil)
      else { return }
      sentType = CGImageSourceGetType(read) as String?
      sentPlace =
        (CGImageSourceCopyPropertiesAtIndex(read, 0, nil) as? [CFString: Any])?[
          kCGImagePropertyGPSDictionary] != nil
    }
    let loaded = try #require(
      AttachmentLoader.load(document: source, in: room.outgoingDirectory))
    await room.send(batch: [loaded], caption: "")
    #expect(sentType == UTType.jpeg.identifier)
    #expect(!sentPlace)
    #expect(sent(repository).map(\.fileURL.lastPathComponent) == ["IMG_2.jpg"])
    #expect(sent(repository).map(\.mimeType) == ["image/jpeg"])
    #expect(
      try FileManager.default.contentsOfDirectory(
        atPath: room.outgoingDirectory.path(percentEncoded: false)
      ).isEmpty)
  }

  @Test func aFileThatKeepsItsPlaceIsNotSentAndTheUserIsTold() async throws {
    let repository = FakeTimelineRepository()
    let room = room(repository)
    let broken = try TestMedia.file(Data([1]), named: "broken.jpg")
    let good = try TestMedia.file(TestMedia.png, named: "good.png")
    let items = [broken, good].compactMap {
      AttachmentLoader.load(document: $0, in: room.outgoingDirectory)
    }
    await room.send(batch: items, caption: "Hi")
    #expect(sent(repository).map(\.fileURL.lastPathComponent) == ["good.png"])
    #expect(sent(repository).map(\.caption) == ["Hi"])
    #expect(
      room.errorMessage == "This file was not sent: its location could not be removed.")
  }

  @Test func aSharedFileThatCannotBeCleanedIsStillReportedAfterTheOthers() async throws {
    let repository = FakeTimelineRepository()
    let room = room(repository)
    let broken = try TestMedia.file(Data([1]), named: "broken.jpg")
    let good = try TestMedia.file(TestMedia.png, named: "good.png")
    await room.apply(IncomingShare(text: nil, files: [broken, good]))
    #expect(sent(repository).count == 1)
    #expect(
      room.errorMessage == "This file was not sent: its location could not be removed.")
  }

  @Test func theCaptionComesBackWhenEveryFileIsRefused() async throws {
    let repository = FakeTimelineRepository()
    let room = room(repository)
    let broken = try TestMedia.file(Data([1]), named: "broken.jpg")
    let item = try #require(
      AttachmentLoader.load(document: broken, in: room.outgoingDirectory))
    room.draft = "Look at this"
    await room.send(batch: [item], caption: "Look at this")
    #expect(sent(repository).isEmpty)
    #expect(room.draft == "Look at this")
  }
}
