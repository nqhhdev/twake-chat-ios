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
    #expect(
      data.range(of: Data(TestMedia.place.utf8)) == nil, sourceLocation: sourceLocation)
    #expect(data.range(of: Data("GPSL".utf8)) == nil, sourceLocation: sourceLocation)
    let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
    for index in 0..<CGImageSourceGetCount(source) {
      #expect(!PictureMetadata.hasLocation(source, at: index), sourceLocation: sourceLocation)
    }
  }

  private func properties(_ url: URL) throws -> [CFString: Any] {
    let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
    return try #require(
      CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
  }

  private func pixels(_ url: URL) throws -> Data {
    let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
    let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    return try #require(decoded.dataProvider?.data) as Data
  }

  private func samples(_ url: URL) async throws -> [Data] {
    let asset = AVURLAsset(url: url)
    let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
    reader.add(output)
    #expect(reader.startReading())
    var samples: [Data] = []
    while let sample = output.copyNextSampleBuffer() {
      if let block = CMSampleBufferGetDataBuffer(sample) {
        samples.append(try block.dataBytes())
      }
    }
    #expect(!samples.isEmpty)
    return samples
  }

  private func leftovers() -> [String] {
    (try? FileManager.default.contentsOfDirectory(
      atPath: account.path(percentEncoded: false))) ?? []
  }

  @Test(arguments: ["jpg", "png", "tiff", "gif", "webp"])
  func thePlaceIsRemovedWithoutReencoding(format: String) async throws {
    let data =
      switch format {
      case "jpg": try TestMedia.locatedJpeg()
      case "png": try TestMedia.locatedPng()
      case "tiff": try TestMedia.picture(.tiff, located: true, orientation: 6)
      case "gif": try TestMedia.locatedGif()
      default: try TestMedia.locatedWebP()
      }
    let original = try TestMedia.file(data, named: "picture.\(format)")
    #expect(data.range(of: Data(TestMedia.place.utf8)) != nil)

    let ready = try await prepare(original, kind: image)

    #expect(ready.isCopy)
    #expect(ready.fileURL.lastPathComponent == "picture.\(format)")
    try expectNoPlace(ready.fileURL)
    #expect(ready.size == (try Data(contentsOf: ready.fileURL)).count)
    #expect(try pixels(ready.fileURL) == pixels(original))
    let before = try properties(original)[kCGImagePropertyOrientation] as? Int
    #expect(try properties(ready.fileURL)[kCGImagePropertyOrientation] as? Int == before)
    let count = { (url: URL) in
      CGImageSourceCreateWithURL(url as CFURL, nil).map(CGImageSourceGetCount)
    }
    #expect(count(ready.fileURL) == count(original))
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

  @Test func aLargeHeicKeepsItsFullSize() async throws {
    let data = try HeicFixture.large.data()
    let ready = try await prepare(TestMedia.file(data, named: "big.heic"), kind: image)
    #expect(ready.kind == .image(width: 8064, height: 6048))
    try expectNoPlace(ready.fileURL)
  }

  @Test(arguments: [UTType.jpeg, .png, .gif, .tiff])
  func aPictureWithoutAPlaceIsSentAsItIs(type: UTType) async throws {
    let original = try TestMedia.file(TestMedia.picture(type), named: "plain")
    let ready = try await prepare(original, kind: image)
    #expect(!ready.isCopy)
    #expect(ready.fileURL == original)
    #expect(leftovers().isEmpty)
  }

  @Test func aDocumentStaysAsItIs() async throws {
    let data = try TestMedia.locatedJpeg()
    let original = try TestMedia.file(data, named: "scan.jpg")
    let ready = try await prepare(original, kind: .file)
    #expect(ready.fileURL == original)
    #expect(try Data(contentsOf: original) == data)
  }

  @Test(arguments: [AVFileType.mov, .mp4], [false, true])
  func theVideoLosesItsPlaceAndKeepsItsPictures(type: AVFileType, timed: Bool) async throws {
    let original = try await TestMedia.video(type, located: true, timed: timed)
    let place = Data(TestMedia.coordinates.utf8)
    #expect(try Data(contentsOf: original).range(of: place) != nil)

    let ready = try await prepare(original, kind: video)

    #expect(ready.isCopy)
    #expect(ready.fileURL.lastPathComponent == original.lastPathComponent)
    let data = try Data(contentsOf: ready.fileURL)
    #expect(data.range(of: place) == nil)
    #expect(data.range(of: Data(TestMedia.place.utf8)) == nil)
    #expect(data.count == (try Data(contentsOf: original)).count)
    let asset = AVURLAsset(url: ready.fileURL)
    let metadata = try await asset.load(.metadata)
    #expect(!metadata.contains { $0.identifier?.rawValue.contains("location") == true })
    #expect(try await asset.loadTracks(withMediaType: .video).count == 1)
    #expect(try await asset.loadTracks(withMediaType: .metadata).isEmpty)
    #expect(try await samples(ready.fileURL) == samples(original))
  }

  @Test func aVideoWithoutAPlaceIsSentAsItIs() async throws {
    let original = try await TestMedia.video(.mp4, located: false)
    let ready = try await prepare(original, kind: video)
    #expect(ready.fileURL == original)
    #expect(leftovers().isEmpty)
  }

  @Test(arguments: ["broken.jpg", "clip.mkv"])
  func whatCannotBeCleanedThrowsAndLeavesNothing(name: String) async throws {
    let original = try TestMedia.file(Data([0xFF, 0xD8, 0xFF, 0xE1, 0xFF, 0xFF, 1]), named: name)
    let kind = name.hasSuffix("mkv") ? video : image
    await #expect(throws: (any Error).self) { try await prepare(original, kind: kind) }
    #expect(leftovers().isEmpty)
  }

  @Test func cancellingLeavesNoCopy() async throws {
    let original = try TestMedia.file(TestMedia.locatedJpeg(), named: "a.jpg")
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
    let original = try TestMedia.file(TestMedia.locatedJpeg(), named: "a.jpg")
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
    let prepared = try #require(PreparedPicture.prepare(try TestMedia.locatedJpeg()))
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
      sentPlace = PictureMetadata.hasLocation(read, at: 0)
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
}
