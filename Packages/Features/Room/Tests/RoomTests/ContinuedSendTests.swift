import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
private final class RecordedSend: ContinuedSend {
  private(set) var uploads: [Double] = []
  private(set) var isAbandoned = false

  func compressed(_ fraction: Double) {}
  func uploaded(_ fraction: Double) { uploads.append(fraction) }
  func abandon() { isAbandoned = true }
}

@MainActor
private final class RecordedSends: SendContinuing {
  private(set) var sizes: [Int?] = []
  private(set) var rooms: [String] = []
  private(set) var sends: [RecordedSend] = []

  func begin(bytes: Int?, roomId: String) -> (any ContinuedSend)? {
    sizes.append(bytes)
    rooms.append(roomId)
    let send = RecordedSend()
    sends.append(send)
    return send
  }
}

@MainActor
@Suite(.serialized)
struct ContinuedSendTests {
  private let repository = FakeTimelineRepository()
  private let media = FakeMediaRepository()
  private let continued = RecordedSends()

  private func room() -> RoomViewModel {
    let room = RoomViewModel(roomId: "!r", roomName: "Team", repository: repository, media: media)
    room.continuedSends = continued
    return room
  }

  private func file() throws -> URL {
    try TestMedia.file(TestMedia.png, named: "report.bin")
  }

  @Test func aSentFileIsAnnouncedAndFollowsTheQueuedUpload() async throws {
    repository.reportedQueuedUploadProgress = [0.5, 1]
    let room = room()
    await room.send(attachment: .file, fileURL: try file(), mimeType: nil, size: 42)
    await waitUntil { continued.sends.first?.uploads == [0.5, 1] }
    #expect(continued.sizes == [42])
    #expect(continued.rooms == ["!r"])
    #expect(continued.sends.first?.isAbandoned == false)
  }

  @Test func aVoiceMessageIsNotAnnounced() async throws {
    let room = room()
    await room.send(attachment: .audio(duration: 1), fileURL: try file(), mimeType: nil, size: 42)
    #expect(continued.sizes.isEmpty)
  }

  @Test func aThrownAlbumUploadAbandonsEverySend() async throws {
    repository.actionResult = .failure(.uploadFailed)
    let pictures = try ["a.png", "b.png"].map {
      AttachmentLoader.Loaded(
        kind: .image(width: 1, height: 1), fileURL: try TestMedia.file(TestMedia.png, named: $0),
        mimeType: "image/png", size: 42)
    }
    await room().send(batch: pictures, caption: "")
    let albums = repository.calls.compactMap { call -> String? in
      if case .attachment(let attachment) = call { attachment.batchId } else { nil }
    }
    #expect(albums.count == 2)
    #expect(continued.sends.map(\.isAbandoned) == [true, true])
  }

  @Test func aFailedSendIsTakenOutOfTheProgress() async throws {
    repository.actionResult = .failure(.uploadFailed)
    let room = room()
    await room.send(attachment: .file, fileURL: try file(), mimeType: nil, size: 42)
    #expect(continued.sends.first?.isAbandoned == true)
  }
}
