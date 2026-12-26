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
  }

  @Test func aKeptCardShowsAtOnceAndTheNextOpeningDropsADeletedOne() async {
    repository.states = [RoomMeetingState(stateKey: "k", content: .pointer(eventId: "$a"))]
    repository.publish(card, for: "$a")

    let first = RoomMeetingsViewModel(repository: repository, roomId: "!r")
    await first.load()
    #expect(first.meetings.first?.card == card)
    await first.refresh(first.meetings[0])
    #expect(first.meetings.first?.card == card)

    repository.server = ["$a": .unavailable]
    let second = RoomMeetingsViewModel(repository: repository, roomId: "!r")
    await second.load()
    #expect(second.meetings.first?.card == card)
    await second.refresh(second.meetings[0])
    await second.refresh(second.meetings[0])
    #expect(second.meetings.first?.card == nil)
    #expect(repository.requests.filter { $0 == "reread $a" }.count == 2)
  }

  @Test func aRedactedPointerGivesItsFollowSlotToTheNextUndecryptedOne() async {
    repository.states = (0..<6).map {
      RoomMeetingState(stateKey: "\($0)", content: .pointer(eventId: "$\($0)"))
    }
    repository.server = ["$0": .unavailable]
    let viewModel = RoomMeetingsViewModel(repository: repository, roomId: "!r")

    await viewModel.load()
    while repository.followed.count < 4 { await Task.yield() }
    #expect(repository.followed == ["$1", "$2", "$3", "$4"])

    repository.yield(.unavailable, for: "$1")
    while !repository.followed.contains("$5") { await Task.yield() }
  }

  @Test func theRightToRemoveFollowsTheLiveDetails() async {
    let details = FakeRoomDetailsRepository()
    details.roomMeetings = repository
    let viewModel = RoomDetailsViewModel(roomId: "!r", repository: details, onLeft: {})
    for allowed in [false, true, false] {
      details.detailsResult = .success(
        RoomDetails(
          id: "!r", name: "Team", topic: nil, alias: nil, isDirect: false, isEncrypted: false,
          isPublic: false, joinedMemberCount: 2, canManageMeetings: allowed))
      await viewModel.load()
      #expect(viewModel.meetings?.canManage == allowed)
    }
    #expect(!repository.requests.contains("states"))
  }

  @Test func theMenuFollowsTheLiveRightToSendTheState() async {
    let details = FakeRoomDetailsRepository()
    let timeline = FakeTimelineRepository()
    timeline.roomMeetings = repository
    let viewModel = RoomViewModel(
      roomId: "!r", roomName: "Team", repository: timeline, media: FakeMediaRepository(),
      details: details)
    let message = message()
    for allowed in [false, true, false] {
      details.detailsResult = .success(
        RoomDetails(
          id: "!r", name: "Team", topic: nil, alias: nil, isDirect: false, isEncrypted: false,
          isPublic: false, joinedMemberCount: 2, canManageMeetings: allowed))
      await viewModel.loadRoomState()
      let context = viewModel.actionContext(for: message, media: [message])
      #expect(context.canAssociateMeeting == allowed)
    }
  }

  @Test func removesAMeetingAndKeepsItWhenTheServerRefuses() async {
    repository.states = [RoomMeetingState(stateKey: "k", content: .meeting(card))]
    let viewModel = RoomMeetingsViewModel(repository: repository, roomId: "!r")
    await viewModel.load()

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

    viewModel.canManageMeetings = true
    #expect(viewModel.actionContext(for: message, media: [message]).canAssociateMeeting)

    repository.states = [RoomMeetingState(stateKey: "k", content: .pointer(eventId: "$b"))]
    repository.publish(card, for: "$b")
    await viewModel.loadMeetingLinks(for: message)
    #expect(!viewModel.actionContext(for: message, media: [message]).canAssociateMeeting)
    #expect(repository.requests.isEmpty)
  }

  @Test func showsAnErrorWhenTheStateCannotBeReadAndReadsOnce() async {
    repository.states = nil
    let viewModel = RoomMeetingsViewModel(repository: repository, roomId: "!r")

    await viewModel.load()
    #expect(viewModel.loadFailed)
    #expect(viewModel.showsSection)

    repository.states = [RoomMeetingState(stateKey: "k", content: .meeting(card))]
    await viewModel.load()
    await viewModel.load()
    #expect(!viewModel.loadFailed)
    #expect(repository.requests == ["states", "states"])
  }

  @Test func followsOnlyTheNewestFourWithoutDetails() async {
    repository.states = (0..<6).map {
      RoomMeetingState(stateKey: "\($0)", content: .pointer(eventId: "$\($0)"))
    }
    let viewModel = RoomMeetingsViewModel(repository: repository, roomId: "!r")

    await viewModel.load()
    while repository.followed.count < 4 { await Task.yield() }

    #expect(repository.followed == ["$0", "$1", "$2", "$3"])
    repository.publish(card, for: "$0")
    while !repository.followed.contains("$4") { await Task.yield() }
  }

  @Test func showsOneUidOnceAndRemovesEveryCopy() async {
    repository.states = [
      RoomMeetingState(stateKey: "new", content: .meeting(card)),
      RoomMeetingState(stateKey: "old", content: .meeting(card)),
    ]
    let viewModel = RoomMeetingsViewModel(repository: repository, roomId: "!r")
    await viewModel.load()

    #expect(viewModel.meetings.map(\.stateKey) == ["new"])
    await viewModel.remove(viewModel.meetings[0])

    #expect(repository.removed == ["new", "old"])
    #expect(viewModel.meetings.isEmpty)
  }

  @Test func aMeetingRowOffersTheCalendarOnlyWithDetails() throws {
    let viewModel = RoomMeetingsViewModel(
      repository: FakeRoomMeetingsRepository(), roomId: "!r:x")
    let card = MeetingCard(
      title: "Weekly sync",
      schedule: .timed(
        start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 3600)))

    let draft = try #require(
      viewModel.calendarDraft(for: RoomMeeting(stateKey: "a", card: card)))

    #expect(draft.title == "Weekly sync")
    #expect(draft.notes?.contains("https://links.twake.app/chat/!r:x?via=x") == true)
    #expect(viewModel.calendarDraft(for: RoomMeeting(stateKey: "b", card: nil)) == nil)
  }

  @Test func associatingWritesTheCardsEvent() async {
    let viewModel = room()

    await viewModel.associateMeeting(message())

    #expect(repository.associated == ["$a"])
    #expect(viewModel.toast != nil)
  }
}
