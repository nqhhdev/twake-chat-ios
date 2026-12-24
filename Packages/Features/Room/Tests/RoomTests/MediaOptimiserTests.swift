import AVFoundation
import Domain
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import Room

@Suite(.serialized)
struct MediaOptimiserTests {
  private let account = OutgoingFiles.directory(for: "optimise-\(UUID().uuidString)")
  private let image = OutgoingAttachment.Kind.image(width: nil, height: nil)
  private let video = OutgoingAttachment.Kind.video(width: nil, height: nil, duration: nil)

  private func prepare(
    _ url: URL, kind: OutgoingAttachment.Kind, quality: MediaQuality,
    progress: @escaping @Sendable (Double) -> Void = { _ in }
  ) async throws -> MediaPreparer.Prepared {
    try await MediaPreparer.prepare(
      url, kind: kind, mimeType: nil, size: nil, quality: quality, in: account,
      progress: progress)
  }

  private func leftovers() -> [String] {
    (try? FileManager.default.contentsOfDirectory(
      atPath: account.path(percentEncoded: false))) ?? []
  }

  private func size(_ url: URL) -> Int {
    (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
  }

  private func expectNoPlace(_ url: URL, sourceLocation: SourceLocation = #_sourceLocation) throws {
    let data = try Data(contentsOf: url)
    for text in [TestMedia.place, TestMedia.coordinates, "GPSL"] {
      #expect(data.range(of: Data(text.utf8)) == nil, "\(text)", sourceLocation: sourceLocation)
    }
  }

  private func large() throws -> URL {
    try TestMedia.file(
      try TestMedia.noisePicture(.jpeg, width: 5000, height: 400), named: "large.jpg")
  }

  @Test func anOptimisedPhotoFitsTheBoundAndAnOriginalOneKeepsItsSize() async throws {
    let file = try large()
    let original = try await prepare(file, kind: image, quality: .original)
    let before = leftovers().count
    let optimised = try await prepare(file, kind: image, quality: .optimised)

    let kept = try #require(ImageDecoding.shownSize(of: original.fileURL))
    let bounded = try #require(ImageDecoding.shownSize(of: optimised.fileURL))
    #expect(kept.width == 5000)
    #expect(bounded.width == MediaPreparer.longestPhotoSide)
    #expect(size(optimised.fileURL) < size(original.fileURL))
    #expect(optimised.size == size(optimised.fileURL))
    #expect(leftovers().count == before + 1)
  }

  @Test func anOptimisedPhotoCarriesNoPlaceAndStaysUpright() async throws {
    let file = try TestMedia.file(
      try TestMedia.noisePicture(
        .jpeg, width: 5000, height: 400, located: true, orientation: 6),
      named: "turned.jpg")
    let optimised = try await prepare(file, kind: image, quality: .optimised)

    try expectNoPlace(optimised.fileURL)
    let shown = try #require(ImageDecoding.shownSize(of: optimised.fileURL))
    #expect(shown.height > shown.width)
    #expect(shown.height <= MediaPreparer.longestPhotoSide)
    #expect(size(optimised.fileURL) <= size(file))
  }

  @Test func aLargeGifIsLeftAlone() async throws {
    let file = try TestMedia.file(
      try TestMedia.picture(.gif, width: 4200, height: 8), named: "wide.gif")
    let optimised = try await prepare(file, kind: image, quality: .optimised)
    #expect(ImageDecoding.shownSize(of: optimised.fileURL)?.width == 4200)
  }

  @Test func aLargeVideoIsEncodedSmallerWithItsSoundAndWithoutItsPlace() async throws {
    let file = try await TestMedia.video(
      .mov, marked: true, width: 2048, height: 1152, frames: 8)
    let original = try await prepare(file, kind: video, quality: .original)
    let before = leftovers().count
    let optimised = try await prepare(file, kind: video, quality: .optimised)

    let facts = try await MediaPreparer.videoFacts(of: optimised.fileURL)
    #expect(max(facts.width, facts.height) <= 1920)
    #expect(min(facts.width, facts.height) <= 1080)
    #expect(facts.height > facts.width)
    #expect(facts.sounds == 1)
    #expect(abs(facts.duration - 1) <= 0.5)
    #expect(size(optimised.fileURL) < size(original.fileURL))
    #expect(optimised.mimeType == "video/mp4")
    try expectNoPlace(optimised.fileURL)
    #expect(leftovers().count == before + 1)
  }

  @Test func aSmallVideoIsNotEncodedAgain() async throws {
    let file = try await TestMedia.video(.mov, marked: false)
    let optimised = try await prepare(file, kind: video, quality: .optimised)
    #expect(optimised.fileURL.pathExtension == "mov")
    #expect(size(optimised.fileURL) <= size(file))
  }

  @Test(arguments: [
    (1920, 1080, 1_000_000, false), (1080, 1920, 1_000_000, false),
    (1920, 1080, 1_000_001, true), (1922, 1080, 1000, true), (1440, 1440, 1000, true),
    (3840, 2160, 1000, true),
  ])
  func onlyAVideoAboveTheBoundsOrTheBitRateIsEncoded(
    width: Int, height: Int, bytes: Int, expected: Bool
  ) {
    let facts = MediaPreparer.VideoFacts(
      width: width, height: height, duration: 1, bytes: bytes, sounds: 1)
    #expect(facts.needsEncoding == expected)
  }

  @Test func aPhotoEstimateShrinksOnlyAboveTheBound() {
    #expect(MediaPreparer.estimatedPictureSize(bytes: 100, width: 4096, height: 10) == 100)
    #expect(MediaPreparer.estimatedPictureSize(bytes: 100, width: 8192, height: 10) == 25)
  }

  @MainActor
  @Test func optimisedIsOfferedOnlyForAnOriginalAboveTheLimit() {
    let items = [
      AttachmentLoader.Loaded(
        kind: video, fileURL: URL(filePath: "/a.mov"), mimeType: nil, size: 11)
    ]
    let offers = SendPreviewSheet.offersOptimised
    #expect(offers(items, .original, 10))
    #expect(!offers(items, .original, 11))
    #expect(!offers(items, .optimised, 10))
  }

  @Test func cancellingAnExportDeletesItsFiles() async throws {
    let file = try await TestMedia.video(
      .mov, marked: false, width: 2048, height: 1152, frames: 8)
    let task = Task {
      try await prepare(file, kind: video, quality: .optimised) { _ in
        withUnsafeCurrentTask { $0?.cancel() }
      }
    }
    await #expect(throws: CancellationError.self) { _ = try await task.value }
    #expect(leftovers().isEmpty)
  }

  @Test func signingOutDuringAnExportDeletesItsFiles() async throws {
    let file = try await TestMedia.video(
      .mov, marked: false, width: 2048, height: 1152, frames: 8)
    let account = account
    await #expect(throws: CancellationError.self) {
      _ = try await prepare(file, kind: video, quality: .optimised) { _ in
        OutgoingFiles.close(account, staging: account.appending(path: "none"))
      }
    }
    #expect(leftovers().isEmpty)
  }
}
