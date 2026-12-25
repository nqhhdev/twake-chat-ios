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

  private func room(uploadLimit: Int? = nil, drive: FakeDrive? = nil) -> RoomViewModel {
    let media = FakeMediaRepository()
    media.uploadLimit = uploadLimit
    let access = drive.map {
      DriveAccess(repository: $0) { _ throws(DriveError) in throw .cancelled }
    }
    return RoomViewModel(
      roomId: "!r:example.org", roomName: "Team", repository: repository, media: media,
      drive: access, dataSaver: saver)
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

  @Test(arguments: [(-1, 4096), (0, 4400)])
  func aSharedPhotoOverTheUploadLimitIsSentOptimised(spare: Int, width: Int) async throws {
    saver.mediaQuality = .original
    let file = try locatedPicture()
    let size = try #require(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize)
    let sent = keepSentFiles()

    await room(uploadLimit: size + spare).apply(IncomingShare(text: nil, files: [file]))

    #expect(sent.files.map(\.width) == [width])
    #expect(saver.mediaQuality == .original)
  }

  @Test func theFailureOfOneSharedFileStaysAfterTheNextWasSent() async throws {
    repository.actionResult = .failure(.network)
    repository.beforeAttachmentSent = { [repository] in
      if repository.calls.count == 2 { repository.actionResult = .success(()) }
    }
    let files = [
      try TestMedia.file(Data("a".utf8), named: "a.pdf"),
      try TestMedia.file(Data("b".utf8), named: "b.pdf"),
    ]
    let room = room()

    await room.apply(IncomingShare(text: nil, files: files))

    #expect(repository.calls.count == 2)
    #expect(room.errorMessage == RoomViewModel.attachmentFailureMessage(.network))
  }

  @Test(arguments: [(MediaQuality.optimised, 4096), (.original, 4400)])
  func aDrivePhotoFollowsTheSetting(quality: MediaQuality, width: Int) async throws {
    saver.mediaQuality = quality
    let drive = FakeDrive()
    drive.content = try TestMedia.noisePicture(.jpeg, width: 4400, height: 1500)
    let document = DriveDocument(
      id: "a", name: "large.jpg", size: 1, mimeType: "image/jpeg", sharingLink: nil,
      downloadLink: URL(string: "https://d.example.org/a"))
    let sent = keepSentFiles()

    await room(drive: drive).finishDrivePick(.picked([document]))

    #expect(sent.files.map(\.width) == [width])
  }
}
