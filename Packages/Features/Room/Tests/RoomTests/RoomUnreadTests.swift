import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct RoomUnreadTests {
  private let date = Date(timeIntervalSince1970: 1_700_000_000)

  private func item(_ id: String, own: Bool = false, sender: String = "@bob:example.org")
    -> TimelineItem
  {
    TimelineItem(
      id: id,
      kind: .message(
        TimelineMessage(
          eventId: id, senderId: own ? "@me:example.org" : sender, senderName: "Bob", isOwn: own,
          date: date.addingTimeInterval(Double(id.dropFirst()) ?? 0), body: .text("hello"))))
  }

  private let marker = TimelineItem(id: "sdk-marker", kind: .readMarker)

  private func viewModel(
    _ repository: FakeTimelineRepository, memory: TimelineScrollMemory? = nil,
    threadRootId: String? = nil
  ) -> RoomViewModel {
    let viewModel = RoomViewModel(
      roomId: "!room:example.org", roomName: "Team", repository: repository,
      media: FakeMediaRepository(), threadRootId: threadRootId, scrollMemory: memory)
    viewModel.unreadHoldLimit = .seconds(600)
    return viewModel
  }

  private func unread(after eventId: String = "$1") -> FakeTimelineRepository {
    let repository = FakeTimelineRepository()
    repository.position = ReadPosition(eventId: eventId)
    return repository
  }

  private func open(
    _ viewModel: RoomViewModel, _ repository: FakeTimelineRepository
  ) async -> Task<Void, Never> {
    let task = Task { await viewModel.start() }
    await waitUntil { repository.calls.contains(.open) }
    return task
  }

  private func ids(_ viewModel: RoomViewModel) -> [String] {
    viewModel.rows.map(\.id)
  }

  private func close(_ repository: FakeTimelineRepository, _ task: Task<Void, Never>) async {
    repository.finish()
    await task.value
  }

  private let divider = RoomViewModel.unreadDividerId

  @Test func aReadMarkerBecomesOneDividerAndTheChatOpensThere() async {
    let repository = unread(after: "$hidden")
    let viewModel = viewModel(repository)
    let task = await open(viewModel, repository)

    repository.publish([item("$1"), marker, item("$2"), item("$3")])
    await waitUntil { viewModel.restoreTarget != nil }

    #expect(ids(viewModel) == ["$1", divider, "$2", "$3"])
    #expect(viewModel.restoreTarget == divider)
    #expect(viewModel.unread.count == 2)
    await close(repository, task)
  }

  @Test func theDividerStaysWhenTheSDKMovesItsMarker() async {
    let repository = unread()
    let viewModel = viewModel(repository)
    let task = await open(viewModel, repository)
    repository.publish([item("$1"), marker, item("$2")])
    await waitUntil { viewModel.unread.count == 1 }

    repository.publish([item("$1"), item("$2"), marker, item("$3")])
    await waitUntil { viewModel.unread.count == 2 }

    #expect(ids(viewModel) == ["$1", divider, "$2", "$3"])
    await close(repository, task)
  }

  @Test func anUnloadedMarkerIsReachedByAPageBeforeTheFirstFrame() async {
    let repository = unread()
    let viewModel = viewModel(repository)
    let task = await open(viewModel, repository)

    repository.publish([item("$3")])
    await waitUntil { repository.calls.contains(.loadOlder) }
    #expect(viewModel.state == .loading)
    repository.publish([item("$1"), item("$2"), item("$3")])
    await waitUntil { viewModel.restoreTarget != nil }

    #expect(viewModel.restoreTarget == divider)
    #expect(ids(viewModel) == ["$1", divider, "$2", "$3"])
    await close(repository, task)
  }

  @Test func aMarkerOutOfReachOpensAtTheBottomWithoutANumber() async {
    let repository = unread()
    let viewModel = viewModel(repository)
    let task = await open(viewModel, repository)

    repository.publish([item("$9")])
    await waitUntil { viewModel.state != .loading }

    #expect(repository.calls.filter { $0 == .loadOlder }.count == 3)
    #expect(viewModel.restoreTarget == nil)
    #expect(viewModel.unread.isBeyondLoaded)
    #expect(viewModel.showsUnreadPill(isDividerAbove: false))
    #expect(viewModel.unreadPillTitle == "New messages")
    await close(repository, task)
  }

  @Test func thePillLoadsUpToTheMarkerAndScrollsThere() async {
    let repository = unread()
    let viewModel = viewModel(repository)
    let task = await open(viewModel, repository)
    repository.publish([item("$9")])
    await waitUntil { viewModel.state != .loading }
    let pages = { repository.calls.filter { $0 == .loadOlder }.count }
    let loaded = pages()

    let tap = Task { await viewModel.showFirstUnread() }
    await waitUntil { pages() > loaded }
    repository.publish([item("$1"), item("$2"), item("$9")])
    await tap.value

    #expect(viewModel.unreadTarget == divider)
    #expect(viewModel.unread.count == 2)
    await close(repository, task)
  }

  @Test func aLateMarkerAddsTheDividerWithoutMovingTheReader() async {
    let repository = unread()
    let viewModel = viewModel(repository)
    let (gate, expire) = AsyncStream<Void>.makeStream()
    viewModel.waitForUnreadLimit = { _ in for await _ in gate { return } }
    let task = await open(viewModel, repository)
    repository.publish([])
    await waitUntil { viewModel.heldItems != nil }
    expire.yield()
    await waitUntil { viewModel.state == .loaded([]) }

    repository.publish([item("$1"), item("$2")])
    await waitUntil { viewModel.unread.count == 1 }

    #expect(ids(viewModel) == ["$1", divider, "$2"])
    #expect(viewModel.restoreTarget == nil)
    await close(repository, task)
  }

  @Test func aRememberedPositionWins() async {
    let repository = unread()
    let memory = TimelineScrollMemory()
    memory.remember(.message(eventId: "$1"), ofRoom: "!room:example.org")
    let viewModel = viewModel(repository, memory: memory)
    let task = await open(viewModel, repository)

    repository.publish([item("$1"), item("$2")])
    await waitUntil { viewModel.restoreTarget != nil }

    #expect(viewModel.restoreTarget == "$1")
    #expect(!repository.calls.contains(.loadOlder))
    await close(repository, task)
  }

  @Test func aMessageLinkWins() async {
    let repository = unread()
    let viewModel = viewModel(repository)
    viewModel.pendingEventId = "$3"
    let task = await open(viewModel, repository)

    repository.publish([item("$1"), item("$2"), item("$3")])
    await waitUntil { viewModel.scrollTarget != nil }

    #expect(viewModel.scrollTarget == "$3")
    #expect(viewModel.restoreTarget == nil)
    await close(repository, task)
  }

  @Test func ownAndBlockedMessagesAreNotNew() async {
    let repository = unread()
    let viewModel = viewModel(repository)
    viewModel.blockedUserId = "@eve:example.org"
    let task = await open(viewModel, repository)

    repository.publish([
      item("$1"), item("$2", own: true), item("$3", sender: "@eve:example.org"),
    ])
    await waitUntil { viewModel.state != .loading }

    #expect(!ids(viewModel).contains(divider))
    #expect(!viewModel.showsUnreadPill(isDividerAbove: true))
    #expect(viewModel.restoreTarget == nil)
    await close(repository, task)
  }

  @Test(arguments: [true, false])
  func receiptsAreSentAsBefore(hasUnread: Bool) async {
    let repository = FakeTimelineRepository()
    repository.position = hasUnread ? ReadPosition(eventId: "$1") : nil
    let viewModel = viewModel(repository)
    viewModel.waitForMarkRead = { _ in }
    let task = await open(viewModel, repository)

    repository.publish([item("$1"), item("$2")])
    await waitUntil { repository.calls.contains(.markAsRead) }

    #expect(repository.calls.filter { $0 == .markAsRead }.count == 1)
    await close(repository, task)
  }

  @Test func aThreadFindsItsPlaceByTheReceiptTime() async {
    let repository = FakeTimelineRepository()
    repository.position = ReadPosition(eventId: "$reaction", readAt: date.addingTimeInterval(1))
    let viewModel = viewModel(repository, threadRootId: "$1")
    let task = await open(viewModel, repository)

    repository.publish([item("$1"), item("$2")])
    await waitUntil { viewModel.restoreTarget != nil }

    #expect(ids(viewModel) == ["$1", divider, "$2"])
    await close(repository, task)
  }

  @Test func reopeningAfterLeavingReadsThePositionAgain() async {
    let repository = unread()
    let viewModel = viewModel(repository)
    let first = await open(viewModel, repository)
    repository.publish([item("$1"), item("$2")])
    await waitUntil { viewModel.unread.count == 1 }
    await close(repository, first)
    viewModel.leaveChat()
    repository.position = nil

    let second = Task { await viewModel.start() }
    await waitUntil { repository.calls.filter { $0 == .open }.count == 2 }
    repository.publish([item("$1"), item("$2")])
    await waitUntil { !ids(viewModel).contains(divider) }

    #expect(viewModel.unread.count == 0)
    await close(repository, second)
  }
}
