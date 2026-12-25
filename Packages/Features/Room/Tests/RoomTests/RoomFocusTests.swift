import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct RoomFocusTests {
  private let date = Date(timeIntervalSince1970: 1_700_000_000)

  private func item(_ id: String) -> TimelineItem {
    TimelineItem(
      id: id,
      kind: .message(
        TimelineMessage(
          eventId: id, senderId: "@bob:example.org", senderName: "Bob", isOwn: false,
          date: date.addingTimeInterval(Double(id.dropFirst()) ?? 0), body: .text("hello"))))
  }

  private func open(
    _ repository: FakeTimelineRepository, showing live: [TimelineItem]
  ) async -> (RoomViewModel, Task<Void, Never>) {
    let viewModel = RoomViewModel(
      roomId: "!room:example.org", roomName: "Team", repository: repository,
      media: FakeMediaRepository())
    viewModel.rowsClock = TestClock()
    viewModel.waitForMarkRead = { _ in }
    let task = Task { await viewModel.start() }
    await waitUntil { repository.calls.contains(.open) }
    repository.publish(live)
    await waitUntil { viewModel.state == .loaded(live) }
    return (viewModel, task)
  }

  private func waitForFocus(_ eventId: String, _ repository: FakeTimelineRepository) async {
    await waitUntil { repository.calls.contains(.focus(eventId)) }
  }

  private func close(_ repository: FakeTimelineRepository, _ task: Task<Void, Never>) async {
    repository.finish()
    await task.value
  }

  private func count(_ call: FakeTimelineRepository.Call, _ repository: FakeTimelineRepository)
    -> Int
  {
    repository.calls.filter { $0 == call }.count
  }

  @Test func aTargetThatIsNotLoadedOpensFocusedWithoutPagingTheLiveTimeline() async {
    let repository = FakeTimelineRepository()
    let focused = FakeFocusedTimeline([item("$1"), item("$2")])
    repository.script(focused, on: "$1")
    let (viewModel, task) = await open(repository, showing: [item("$9")])
    let pages = count(.loadOlder, repository)

    await viewModel.jump(toEvent: "$1")

    #expect(viewModel.isFocused)
    #expect(viewModel.state == .loaded([item("$1"), item("$2")]))
    #expect(viewModel.scrollTarget == "$1")
    #expect(viewModel.highlightedEventId == "$1")
    #expect(count(.loadOlder, repository) == pages)
    await viewModel.loadOlder()
    #expect(focused.olderPages == 1)
    #expect(count(.loadOlder, repository) == pages)
    await close(repository, task)
  }

  @Test func aLoadedTargetScrollsAsBefore() async {
    let repository = FakeTimelineRepository()
    let (viewModel, task) = await open(repository, showing: [item("$9")])

    await viewModel.jump(toEvent: "$9")

    #expect(!viewModel.isFocused)
    #expect(viewModel.scrollTarget == "$9")
    #expect(count(.focus("$9"), repository) == 0)
    await close(repository, task)
  }

  @Test func jumpToLatestShowsWhatArrivedAndReleasesTheFocusedTimeline() async {
    let repository = FakeTimelineRepository()
    weak var released: FakeFocusedTimeline?
    do {
      let focused = FakeFocusedTimeline([item("$1")])
      released = focused
      repository.script(focused, on: "$1")
    }
    let (viewModel, task) = await open(repository, showing: [item("$8")])
    await viewModel.jump(toEvent: "$1")
    repository.publish([item("$8"), item("$9")])
    await waitUntil { viewModel.live.items.count == 2 }
    #expect(viewModel.state == .loaded([item("$1")]))

    await viewModel.returnToLive()

    #expect(!viewModel.isFocused)
    #expect(viewModel.state == .loaded([item("$8"), item("$9")]))
    await waitUntil { released == nil }
    #expect(released == nil)
    await close(repository, task)
  }

  @Test func noReceiptIsSentWhileFocused() async {
    let repository = FakeTimelineRepository()
    repository.script(FakeFocusedTimeline([item("$1")]), on: "$1")
    let (viewModel, task) = await open(repository, showing: [item("$9")])
    await waitUntil { repository.calls.contains(.markAsRead) }
    await viewModel.jump(toEvent: "$1")
    let marks = count(.markAsRead, repository)

    viewModel.isFollowingLive = false
    viewModel.isFollowingLive = true
    viewModel.scheduleMarkRead()
    await close(repository, task)

    #expect(count(.markAsRead, repository) == marks)
  }

  @Test func sendingAMessageReturnsToLive() async {
    let repository = FakeTimelineRepository()
    let focused = FakeFocusedTimeline([item("$1")])
    repository.script(focused, on: "$1")
    let (viewModel, task) = await open(repository, showing: [item("$9")])
    await viewModel.jump(toEvent: "$1")
    viewModel.draft = "Hello"

    await viewModel.send()

    #expect(!viewModel.isFocused)
    #expect(viewModel.state == .loaded([item("$9")]))
    #expect(repository.calls.contains(.send("Hello")))
    await waitUntil { focused.closes == 1 }
    await close(repository, task)
  }

  @Test func scrollingForwardToTheNewestEventReturnsToLive() async {
    let repository = FakeTimelineRepository()
    let focused = FakeFocusedTimeline([item("$1")])
    repository.script(focused, on: "$1")
    let (viewModel, task) = await open(repository, showing: [item("$9")])
    await viewModel.jump(toEvent: "$1")

    focused.newerResults = [[item("$1"), item("$2")]]
    await viewModel.loadNewer()
    #expect(viewModel.state == .loaded([item("$1"), item("$2")]))
    await viewModel.readerSettledAtBottom()
    #expect(viewModel.isFocused)
    focused.reachesLiveEdge = true
    await viewModel.loadNewer()
    await viewModel.loadNewer()
    #expect(focused.newerPages == 2)
    await viewModel.readerSettledAtBottom()

    #expect(!viewModel.isFocused)
    #expect(focused.closes == 1)
    await close(repository, task)
  }

  @Test func theLastOfTwoJumpsWins() async {
    let repository = FakeTimelineRepository()
    let slow = FakeFocusedTimeline([item("$1")])
    let fast = FakeFocusedTimeline([item("$2")])
    repository.script(slow, on: "$1")
    repository.script(fast, on: "$2")
    let (release, continuation) = AsyncStream<Void>.makeStream()
    repository.hold(focusOn: "$1") { for await _ in release { return } }
    let (viewModel, task) = await open(repository, showing: [item("$9")])

    let first = Task { await viewModel.jump(toEvent: "$1") }
    await waitUntil { repository.calls.contains(.focus("$1")) }
    await viewModel.jump(toEvent: "$2")
    continuation.yield()
    await first.value

    #expect(viewModel.state == .loaded([item("$2")]))
    #expect(viewModel.scrollTarget == "$2")
    #expect(slow.closes == 1)
    #expect(fast.closes == 0)
    await close(repository, task)
    #expect(fast.closes == 1)
  }

  @Test func whenContextFailsAFewPagesAreLoadedThenTheErrorShows() async {
    let repository = FakeTimelineRepository()
    let (viewModel, task) = await open(repository, showing: [item("$9")])
    viewModel.rowsClock = ImmediateRowsClock()
    let pages = count(.loadOlder, repository)

    await viewModel.jump(toEvent: "$1")

    #expect(!viewModel.isFocused)
    #expect(count(.loadOlder, repository) == pages + RoomViewModel.maxFallbackPages)
    #expect(viewModel.toast == "Could not find that message")
    await close(repository, task)
  }

  @Test func aChatOpenedAgainResumesItsFocusedPlace() async {
    let repository = FakeTimelineRepository()
    let first = FakeFocusedTimeline([item("$1")])
    let second = FakeFocusedTimeline([item("$1"), item("$2")])
    repository.script(first, on: "$1")
    repository.script(second, on: "$1")
    let (viewModel, task) = await open(repository, showing: [item("$9")])
    await viewModel.jump(toEvent: "$1")
    await close(repository, task)
    #expect(first.closes == 1)
    #expect(viewModel.state == .loading)

    let again = Task { await viewModel.start() }
    await waitUntil { viewModel.state == .loaded([item("$1"), item("$2")]) }

    #expect(viewModel.isFocused)
    await close(repository, again)
    #expect(second.closes == 1)
  }

  @Test func aForwardPageWithNothingToShowAsksForTheNextOne() async {
    let repository = FakeTimelineRepository()
    let focused = FakeFocusedTimeline([item("$1")])
    repository.script(focused, on: "$1")
    let (viewModel, task) = await open(repository, showing: [item("$9")])
    await viewModel.jump(toEvent: "$1")
    #expect(viewModel.isFocused)
    viewModel.rowsClock = ImmediateRowsClock()
    focused.newerResults = [nil, nil, [item("$1"), item("$2")]]

    await viewModel.loadNewer()
    await waitUntil { viewModel.state == .loaded([item("$1"), item("$2")]) }
    #expect(focused.newerPages >= 3)
    let pages = focused.newerPages

    await viewModel.loadNewer()

    #expect(focused.newerPages == pages + RoomViewModel.maxEmptyForwardPages)
    await close(repository, task)
  }

  @Test(arguments: [10, 50])
  func aTargetAFocusedTimelineCannotShowKeepsTheCallersLimit(limit: Int) async {
    let repository = FakeTimelineRepository()
    repository.refuse(focusOn: "$1")
    let (viewModel, task) = await open(repository, showing: [item("$9")])
    viewModel.rowsClock = ImmediateRowsClock()
    let pages = count(.loadOlder, repository)

    await viewModel.jump(toEvent: "$1", maxPages: limit)

    #expect(count(.loadOlder, repository) == pages + limit)
    await close(repository, task)
  }

  @Test func progressShowsWhileTheContextIsAsked() async {
    let repository = FakeTimelineRepository()
    repository.script(FakeFocusedTimeline([item("$1")]), on: "$1")
    let (release, continuation) = AsyncStream<Void>.makeStream()
    repository.hold(focusOn: "$1") { for await _ in release { return } }
    let (viewModel, task) = await open(repository, showing: [item("$9")])

    let jump = Task { await viewModel.jump(toEvent: "$1") }
    await waitForFocus("$1", repository)
    #expect(viewModel.isOpeningPlace)
    continuation.yield()
    await jump.value

    #expect(!viewModel.isOpeningPlace)
    await close(repository, task)
  }

  @Test func leavingTheScreenWhileTheContextIsAskedKeepsTheJumpWithoutAnError() async {
    let repository = FakeTimelineRepository()
    repository.script(FakeFocusedTimeline([item("$1")]), on: "$1")
    let (release, continuation) = AsyncStream<Void>.makeStream()
    repository.hold(focusOn: "$1") { for await _ in release { return } }
    let (viewModel, task) = await open(repository, showing: [item("$9")])
    let jump = Task { await viewModel.jump(toEvent: "$1") }
    await waitForFocus("$1", repository)

    await close(repository, task)
    continuation.yield()
    await jump.value

    #expect(viewModel.pendingEventId == "$1")
    #expect(viewModel.toast == nil)
  }

  @Test func laterChangesOfTheFocusedTimelineShow() async {
    let repository = FakeTimelineRepository()
    let focused = FakeFocusedTimeline([item("$1")])
    repository.script(focused, on: "$1")
    let (viewModel, task) = await open(repository, showing: [item("$9")])
    await viewModel.jump(toEvent: "$1")

    focused.publish([item("$1"), item("$2")])

    await waitUntil { viewModel.state == .loaded([item("$1"), item("$2")]) }
    #expect(viewModel.state == .loaded([item("$1"), item("$2")]))
    await close(repository, task)
  }

  @Test func neitherTheBackgroundNorTheScrollMemoryRecordsAFocusedPlace() async {
    let repository = FakeTimelineRepository()
    repository.script(FakeFocusedTimeline([item("$1")]), on: "$1")
    let memory = TimelineScrollMemory()
    let viewModel = RoomViewModel(
      roomId: "!room:example.org", roomName: "Team", repository: repository,
      media: FakeMediaRepository(), scrollMemory: memory)
    viewModel.waitForMarkRead = { _ in }
    let task = Task { await viewModel.start() }
    await waitUntil { repository.calls.contains(.open) }
    repository.publish([item("$9")])
    await waitUntil { repository.calls.contains(.markAsRead) }
    await viewModel.jump(toEvent: "$1")
    let marks = count(.markAsRead, repository)

    viewModel.isSceneActive = false
    viewModel.isSceneActive = true
    viewModel.scheduleMarkRead()
    viewModel.rememberScroll(isAtBottom: false, topRowId: "$1")

    #expect(memory.position(ofRoom: "!room:example.org") == nil)
    await close(repository, task)
    #expect(count(.markAsRead, repository) == marks)
  }

  @Test func aPendingJumpWinsOverAReopenThatFails() async {
    let repository = FakeTimelineRepository()
    repository.script(FakeFocusedTimeline([item("$1")]), on: "$1")
    repository.script(FakeFocusedTimeline([item("$5")]), on: "$5")
    let (viewModel, task) = await open(repository, showing: [item("$9")])
    await viewModel.jump(toEvent: "$1")
    await close(repository, task)
    await viewModel.jump(toEvent: "$5")
    let (reopening, releaseReopen) = AsyncStream<Void>.makeStream()
    let (jumping, releaseJump) = AsyncStream<Void>.makeStream()
    repository.hold(focusOn: "$1") { for await _ in reopening { return } }
    repository.hold(focusOn: "$5") { for await _ in jumping { return } }

    let again = Task { await viewModel.start() }
    await waitUntil { repository.calls.filter { $0 == .open }.count == 2 }
    await waitUntil { count(.focus("$1"), repository) == 2 }
    #expect(viewModel.state == .loading)
    repository.publish([item("$9")])
    await waitForFocus("$5", repository)
    releaseReopen.yield()
    await waitUntil { !viewModel.isFocused }
    releaseJump.yield()

    await waitUntil { viewModel.state == .loaded([item("$5")]) }
    #expect(viewModel.state == .loaded([item("$5")]))
    #expect(viewModel.scrollTarget == "$5")
    await close(repository, again)
  }

  @Test func leavingTheChatDropsAPendingJump() async {
    let repository = FakeTimelineRepository()
    let (viewModel, task) = await open(repository, showing: [item("$9")])
    await close(repository, task)
    await viewModel.jump(toEvent: "$1")
    #expect(viewModel.pendingEventId == "$1")

    viewModel.leaveChat()

    #expect(viewModel.pendingEventId == nil)
  }

  @Test func leavingTheChatDropsTheFocusedTimelineWithoutAReceipt() async {
    let repository = FakeTimelineRepository()
    let focused = FakeFocusedTimeline([item("$1")])
    repository.script(focused, on: "$1")
    let (viewModel, task) = await open(repository, showing: [item("$9")])
    await waitUntil { repository.calls.contains(.markAsRead) }
    await viewModel.jump(toEvent: "$1")
    let marks = count(.markAsRead, repository)

    viewModel.leaveChat()
    await close(repository, task)

    #expect(!viewModel.isFocused)
    #expect(count(.markAsRead, repository) == marks)
    await waitUntil { focused.closes >= 1 }
  }

  @Test func theUnreadPillOpensTheReadPlaceFocused() async {
    let repository = FakeTimelineRepository()
    repository.position = ReadPosition(
      eventId: "$1", readAt: date.addingTimeInterval(1), isOffline: true, isAllRead: false)
    repository.script(FakeFocusedTimeline([item("$1"), item("$2")]), on: "$1")
    let (viewModel, task) = await open(repository, showing: [item("$9")])
    #expect(viewModel.unread.isBeyondLoaded)
    let pages = count(.loadOlder, repository)

    await viewModel.showFirstUnread()

    #expect(viewModel.isFocused)
    #expect(viewModel.unread.firstEventId == "$2")
    #expect(viewModel.unreadTarget == RoomViewModel.unreadDividerId)
    #expect(count(.loadOlder, repository) == pages)
    await close(repository, task)
  }
}

private struct ImmediateRowsClock: Clock {
  struct Instant: InstantProtocol {
    var offset: Duration
    func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
    func duration(to other: Instant) -> Duration { other.offset - offset }
    static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
  }

  var now: Instant { Instant(offset: .zero) }
  var minimumResolution: Duration { .zero }

  func sleep(until deadline: Instant, tolerance: Duration?) async throws {}
}
