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
  private(set) var sends: [RecordedSend] = []

  func begin(bytes: Int?) -> (any ContinuedSend)? {
    sizes.append(bytes)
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
    #expect(continued.sends.first?.isAbandoned == false)
  }

  @Test func aVoiceMessageIsNotAnnounced() async throws {
    let room = room()
    await room.send(attachment: .audio(duration: 1), fileURL: try file(), mimeType: nil, size: 42)
    #expect(continued.sizes.isEmpty)
  }

  @Test func aFailedSendIsTakenOutOfTheProgress() async throws {
    repository.actionResult = .failure(.uploadFailed)
    let room = room()
    await room.send(attachment: .file, fileURL: try file(), mimeType: nil, size: 42)
    #expect(continued.sends.first?.isAbandoned == true)
  }
}
