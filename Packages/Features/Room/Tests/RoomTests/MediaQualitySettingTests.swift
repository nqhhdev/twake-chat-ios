import Domain
import Foundation
import RoomTestSupport
import Synchronization
import Testing

@testable import Room

private struct SentFile {
  let data: Data
  let width: Int?
}

private final class Sent: Sendable {
  private let state = Mutex<[SentFile]>([])
  var files: [SentFile] { state.withLock { $0 } }
  func keep(_ file: SentFile) { state.withLock { $0.append(file) } }
}

@MainActor
struct MediaQualitySettingTests {
  private let saver = DataSaver()
  private let repository = FakeTimelineRepository()

  private func room() -> RoomViewModel {
    RoomViewModel(
      roomId: "!r:example.org", roomName: "Team", repository: repository,
      media: FakeMediaRepository(), dataSaver: saver)
  }

  private func locatedPicture() throws -> URL {
    try TestMedia.file(
      try TestMedia.noisePicture(.jpeg, width: 4400, height: 1500, located: true),
      named: "large.jpg")
  }

  private func keepSentFiles() -> Sent {
    let sent = Sent()
    repository.beforeAttachmentSent = { [repository] in
      guard case .attachment(let attachment) = repository.calls.last,
        let data = try? Data(contentsOf: attachment.fileURL)
      else { return }
      sent.keep(
        SentFile(data: data, width: ImageDecoding.shownSize(of: attachment.fileURL)?.width))
    }
    return sent
  }

  @Test(arguments: [MediaQuality.optimised, .original])
  func thePreviewStartsWithTheStoredChoice(quality: MediaQuality) {
    saver.mediaQuality = quality

    #expect(SendPreviewSheet(items: [], viewModel: room()).quality == quality)
  }

  @Test func inLowDataModeThePreviewStartsOptimised() {
    saver.mediaQuality = .original
    saver.update(NetworkConditions(isConstrained: true))

    #expect(SendPreviewSheet(items: [], viewModel: room()).quality == .optimised)
  }

  @Test func aChoiceMadeInThePreviewDoesNotChangeTheSetting() async throws {
    let item = AttachmentLoader.Loaded(
      kind: .image(width: 4400, height: 1500), fileURL: try locatedPicture(),
      mimeType: "image/jpeg", size: 1)

    let sent = keepSentFiles()

    await room().send(batch: [item], caption: "", quality: .original)

    #expect(sent.files.map(\.width) == [4400])
    #expect(saver.mediaQuality == .optimised)
  }

  @Test(arguments: [(MediaQuality.optimised, 4096), (.original, 4400)])
  func aSharedPhotoFollowsTheSettingAndLosesItsLocation(
    quality: MediaQuality, width: Int
  ) async throws {
    saver.mediaQuality = quality
    let file = try locatedPicture()
    #expect(try Data(contentsOf: file).range(of: Data(TestMedia.place.utf8)) != nil)
    let sent = keepSentFiles()

    await room().apply(IncomingShare(text: nil, files: [file]))

    #expect(sent.files.map(\.width) == [width])
    let data = try #require(sent.files.first).data
    for text in [TestMedia.place, TestMedia.coordinates, "GPSL"] {
      #expect(data.range(of: Data(text.utf8)) == nil, "\(text)")
    }
  }
}
