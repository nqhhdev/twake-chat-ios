import Domain
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct RoomMeetingsViewModelTests {
  private let repository = FakeRoomMeetingsRepository()
  private let card = MeetingCard(
    title: "Weekly sync",
    schedule: .timed(
      start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 60)),
    uid: "u1")

  private func message() -> TimelineMessage {
    TimelineMessage(
      eventId: "$a", senderId: "@bob:x", senderName: "Bob", isOwn: false,
      date: Date(timeIntervalSince1970: 0), body: .text("📅 Weekly sync"), meeting: card)
  }

  private func room() -> RoomViewModel {
    let timeline = FakeTimelineRepository()
    timeline.roomMeetings = repository
    return RoomViewModel(
      roomId: "!r", roomName: "Team", repository: timeline, media: FakeMediaRepository())
  }

  @Test func aPointerIsUnavailableUntilItsKeysArrive() async {
    repository.states = [RoomMeetingState(stateKey: "k", content: .pointer(eventId: "$a"))]
    let viewModel = RoomMeetingsViewModel(repository: repository, roomId: "!r")

    await viewModel.load()
    while !repository.followed.contains("$a") { await Task.yield() }
    #expect(viewModel.meetings == [RoomMeeting(stateKey: "k", eventId: "$a", card: nil)])

    repository.publish(card, for: "$a")
    while viewModel.meetings.first?.card == nil { await Task.yield() }
    #expect(viewModel.meetings.first?.card == card)

    repository.publish(nil, for: "$a")
    while viewModel.meetings.first?.card != nil { await Task.yield() }
  }

  @Test func removesAMeetingAndKeepsItWhenTheServerRefuses() async {
    repository.states = [RoomMeetingState(stateKey: "k", content: .meeting(card))]
    repository.canManage = true
    let viewModel = RoomMeetingsViewModel(repository: repository, roomId: "!r")
    await viewModel.load()
    #expect(viewModel.canManage)

    repository.writeError = .unavailable
    await viewModel.remove(viewModel.meetings[0])
    #expect(viewModel.meetings.count == 1)
    #expect(viewModel.errorMessage != nil)

    repository.writeError = nil
    await viewModel.remove(viewModel.meetings[0])
    #expect(viewModel.meetings.isEmpty)
    #expect(viewModel.errorMessage == nil)
    #expect(repository.removed == ["k"])
  }

  @Test func aCardOffersAssociateOnlyWithTheRightAndForANewUid() async {
    let viewModel = room()
    let message = message()

    await viewModel.loadMeetingLinks(for: message)
    #expect(!viewModel.actionContext(for: message, media: [message]).canAssociateMeeting)

    repository.canManage = true
    await viewModel.loadMeetingLinks(for: message)
    #expect(viewModel.actionContext(for: message, media: [message]).canAssociateMeeting)

    repository.states = [RoomMeetingState(stateKey: "k", content: .pointer(eventId: "$b"))]
    repository.publish(card, for: "$b")
    await viewModel.loadMeetingLinks(for: message)
    #expect(!viewModel.actionContext(for: message, media: [message]).canAssociateMeeting)
  }

  @Test func associatingWritesTheCardsEvent() async {
    let viewModel = room()

    await viewModel.associateMeeting(message())

    #expect(repository.associated == ["$a"])
    #expect(viewModel.toast != nil)
  }
}
