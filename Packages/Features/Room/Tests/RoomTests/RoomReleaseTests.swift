import Domain
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct RoomReleaseTests {
  private func viewModel() -> RoomViewModel {
    RoomViewModel(
      roomId: "!r", roomName: "Team", repository: FakeTimelineRepository(),
      media: FakeMediaRepository())
  }

  @Test func aRoomWithOnlyADraftCanBeReleased() {
    let room = viewModel()
    room.draft = "hello"

    #expect(room.holdsNothingUnsaved)
  }

  @Test func aReplyAnEditOrASendKeepsTheRoom() {
    let replying = viewModel()
    replying.composerMode = .reply(eventId: "$1", to: .init(senderName: "Bob", text: "hi"))
    let editing = viewModel()
    editing.composerMode = .edit(eventId: "$1")
    let sending = viewModel()
    sending.sendingParts = 1

    #expect(!replying.holdsNothingUnsaved)
    #expect(!editing.holdsNothingUnsaved)
    #expect(!sending.holdsNothingUnsaved)
  }

  @Test func aRunningSendOrUploadKeepsTheRoomUntilItEnds() {
    let room = viewModel()

    room.beginSend()
    #expect(!room.holdsNothingUnsaved)

    room.endSend()
    #expect(room.holdsNothingUnsaved)
  }
}
