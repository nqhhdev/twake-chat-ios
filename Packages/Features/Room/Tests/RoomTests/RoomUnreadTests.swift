import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import Testing

@testable import Room

private struct ImmediateClock: Clock {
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

  private func message(_ id: String) -> TimelineMessage {
    TimelineMessage(
      eventId: id, senderId: "@bob:example.org", senderName: "Bob", isOwn: false, date: date,
      body: .text("hello"))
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
    viewModel.isVoiceOverRunning = { false }
    viewModel.waitForSeekLimit = { _ in try? await Task.sleep(for: .seconds(600)) }
    viewModel.rowsClock = TestClock()
    return viewModel
  }

  private func position(
    _ eventId: String, at offset: Double = 1, isOffline: Bool = false, isAllRead: Bool = false
  ) -> ReadPosition {
    ReadPosition(
      eventId: eventId, readAt: date.addingTimeInterval(offset), isOffline: isOffline,
      isAllRead: isAllRead)
  }

  private func unread(after eventId: String = "$1") -> FakeTimelineRepository {
    let repository = FakeTimelineRepository()
    repository.position = position(eventId)
    return repository
  }

  private func open(
    _ viewModel: RoomViewModel, _ repository: FakeTimelineRepository
  ) async -> Task<Void, Never> {
    let task = Task { await viewModel.start() }
    await waitUntil { repository.calls.contains(.open) }
    return task
  }

  private func openWithHold(
    _ viewModel: RoomViewModel, _ repository: FakeTimelineRepository
  ) async -> (Task<Void, Never>, AsyncStream<Void>.Continuation) {
    let (gate, expire) = AsyncStream<Void>.makeStream()
    viewModel.waitForUnreadLimit = { _ in for await _ in gate { return } }
    return (await open(viewModel, repository), expire)
  }

  private let roomId = "!room:example.org"
  private let saved = TimelineScrollMemory.Position.message(eventId: "$0", offset: 12)

  private func openOnSavedPlace() async -> (
    RoomViewModel, FakeTimelineRepository, TimelineScrollMemory, Task<Void, Never>,
    AsyncStream<Void>.Continuation
  ) {
    let repository = unread()
    let memory = TimelineScrollMemory()
    memory.remember(saved, ofRoom: roomId)
    let viewModel = viewModel(repository, memory: memory)
    let (task, expire) = await openWithHold(viewModel, repository)
    return (viewModel, repository, memory, task, expire)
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
    let repository = FakeTimelineRepository()
    repository.position = ReadPosition(eventId: "$hidden")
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
    #expect(viewModel.unreadTarget == nil)
    #expect(ids(viewModel) == ["$1", divider, "$2", "$3"])
    await close(repository, task)
  }

  @Test func aMarkerOutOfReachOpensAtTheBottomWithoutANumber() async {
    let repository = unread()
    let viewModel = viewModel(repository)
    viewModel.rowsClock = ImmediateClock()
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
    viewModel.rowsClock = ImmediateClock()
    let task = await open(viewModel, repository)
    repository.publish([item("$9")])
    await waitUntil { viewModel.state != .loading }
    viewModel.rowsClock = TestClock()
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

  @Test func aMarkerThatComesAfterTheHoldIsScrolledToOnce() async {
    let repository = unread()
    let viewModel = viewModel(repository)
    viewModel.waitForMarkRead = { _ in }
    let (task, expire) = await openWithHold(viewModel, repository)
    repository.publish([])
    await waitUntil { viewModel.heldItems != nil }
    expire.yield()
    await waitUntil { viewModel.state == .loaded([]) }

    repository.publish([item("$9")])
    await waitUntil { ids(viewModel) == ["$9"] }
    for _ in 0..<20 { await Task.yield() }
    #expect(!repository.calls.contains(.markAsRead))

    repository.publish([item("$1"), item("$2"), item("$9")])
    await waitUntil { viewModel.unreadTarget != nil }

    #expect(viewModel.unreadTarget == divider)
    #expect(viewModel.restoreTarget == nil)
    for _ in 0..<20 { await Task.yield() }
    #expect(!repository.calls.contains(.markAsRead))
    viewModel.firstUnreadShown()
    await waitUntil { repository.calls.contains(.markAsRead) }

    viewModel.restoreSettled(isAtBottom: false)
    repository.publish([item("$1"), item("$2"), item("$9"), item("$10")])
    await waitUntil { ids(viewModel).contains("$10") }
    #expect(viewModel.unreadTarget == nil)
    await close(repository, task)
  }

  @Test func aMarkerThatComesAfterTheLimitOnlyShowsThePill() async {
    let repository = unread()
    let viewModel = viewModel(repository)
    viewModel.waitForMarkRead = { _ in }
    let (gate, giveUp) = AsyncStream<Void>.makeStream()
    viewModel.waitForSeekLimit = { limit in
      #expect(limit == .seconds(5))
      for await _ in gate { return }
    }
    let (task, expire) = await openWithHold(viewModel, repository)
    repository.publish([item("$9")])
    await waitUntil { viewModel.heldItems != nil }
    expire.yield()
    await waitUntil { viewModel.seekDeadline != nil }
    for _ in 0..<20 { await Task.yield() }
    #expect(!repository.calls.contains(.markAsRead))

    giveUp.yield()
    await waitUntil { viewModel.listPosition != .seeking }
    repository.publish([item("$1"), item("$2"), item("$9")])
    await waitUntil { ids(viewModel).contains(divider) }

    #expect(viewModel.unreadTarget == nil)
    #expect(viewModel.showsUnreadPill(isDividerAbove: true))
    await close(repository, task)
  }

  enum Interruption: CaseIterable {
    case touch, send, sendWhileHeld, jump
  }

  @Test(arguments: Interruption.allCases)
  func aReaderWhoActedIsNotMovedByALateMarker(_ interruption: Interruption) async {
    let repository = unread()
    let viewModel = viewModel(repository)
    viewModel.waitForMarkRead = { _ in }
    let (task, expire) = await openWithHold(viewModel, repository)
    repository.publish([item("$9")])
    await waitUntil { viewModel.heldItems != nil }
    if interruption == .sendWhileHeld { viewModel.sendCount += 1 }
    expire.yield()
    await waitUntil { viewModel.state != .loading }

    switch interruption {
    case .touch:
      viewModel.readerMoved()
      viewModel.listCameToRest()
    case .send: viewModel.sendCount += 1
    case .sendWhileHeld: break
    case .jump: await viewModel.jump(toEvent: "$9")
    }
    #expect(viewModel.listPosition != .seeking)
    repository.publish([item("$1"), item("$2"), item("$9")])
    await waitUntil { ids(viewModel).contains(divider) }

    #expect(viewModel.unreadTarget == nil)
    await close(repository, task)
  }

  @Test func aLatePageWithNothingNewReleasesTheReceipt() async {
    let repository = unread()
    let viewModel = viewModel(repository)
    viewModel.waitForMarkRead = { _ in }
    let (task, expire) = await openWithHold(viewModel, repository)
    repository.publish([item("$9", own: true)])
    await waitUntil { viewModel.heldItems != nil }
    expire.yield()
    await waitUntil { viewModel.seekDeadline != nil }

    repository.publish([item("$1"), item("$9", own: true)])
    await waitUntil { repository.calls.contains(.markAsRead) }

    #expect(viewModel.unreadTarget == nil)
    await close(repository, task)
  }

  @Test func leavingWhileTheMarkerIsStillSoughtSendsNoReceipt() async {
    let repository = unread()
    let viewModel = viewModel(repository)
    let (task, expire) = await openWithHold(viewModel, repository)
    repository.publish([item("$9")])
    await waitUntil { viewModel.heldItems != nil }
    expire.yield()
    await waitUntil { viewModel.seekDeadline != nil }

    await close(repository, task)

    #expect(!repository.calls.contains(.markAsRead))
  }

  @Test func aRememberedPlaceThatComesAfterTheHoldIsRestoredOnce() async {
    let (viewModel, repository, memory, task, expire) = await openOnSavedPlace()
    viewModel.waitForMarkRead = { _ in }
    repository.publish([item("$9")])
    await waitUntil { repository.calls.contains(.loadOlder) }
    expire.yield()
    await waitUntil { viewModel.seekDeadline != nil }
    viewModel.rememberScroll(isAtBottom: true, topRowId: nil)
    #expect(memory.position(ofRoom: roomId) == saved)

    repository.publish([item("$0"), item("$1"), item("$2"), item("$9")])
    await waitUntil { viewModel.restoreTarget != nil }

    #expect(viewModel.restoreTarget == "$0")
    #expect(viewModel.restoreOffset == 12)
    #expect(viewModel.unreadTarget == nil)
    viewModel.rememberScroll(isAtBottom: true, topRowId: nil)
    #expect(memory.position(ofRoom: roomId) == saved)
    viewModel.restoreSettled(isAtBottom: false)
    viewModel.rememberScroll(isAtBottom: true, topRowId: nil)
    #expect(memory.position(ofRoom: roomId) == .bottom)
    for _ in 0..<20 { await Task.yield() }
    #expect(!repository.calls.contains(.markAsRead))

    viewModel.restoreSettled(isAtBottom: false)
    repository.publish([item("$0"), item("$1"), item("$2"), item("$9"), item("$10")])
    await waitUntil { ids(viewModel).contains("$10") }
    #expect(viewModel.restoreTarget == nil)
    await close(repository, task)
  }

  @Test func theSavedPlaceIsPagedToAfterTheHold() async {
    let (viewModel, repository, _, task, expire) = await openOnSavedPlace()
    viewModel.rowsClock = ImmediateClock()
    repository.publish([])
    await waitUntil { viewModel.heldItems != nil }
    expire.yield()
    await waitUntil { viewModel.state == .loaded([]) }
    #expect(!repository.calls.contains(.loadOlder))

    repository.publish([item("$9")])

    await waitUntil {
      repository.calls.filter { $0 == .loadOlder }.count == RoomViewModel.maxPagesToSavedPlace
    }
    await close(repository, task)
  }

  @Test func aSavedPlaceGivenUpIsKeptUntilTheReaderScrolls() async {
    let (viewModel, repository, memory, task, expire) = await openOnSavedPlace()
    let (gate, giveUp) = AsyncStream<Void>.makeStream()
    viewModel.waitForSeekLimit = { _ in for await _ in gate { return } }
    repository.publish([item("$9")])
    await waitUntil { viewModel.heldItems != nil }
    expire.yield()
    await waitUntil { viewModel.seekDeadline != nil }

    giveUp.yield()
    await waitUntil { viewModel.listPosition != .seeking }
    repository.publish([item("$0"), item("$9")])
    await waitUntil { ids(viewModel).contains("$0") }
    viewModel.rememberScroll(isAtBottom: true, topRowId: nil)

    #expect(viewModel.restoreTarget == nil)
    #expect(memory.position(ofRoom: roomId) == saved)
    viewModel.readerMoved()
    viewModel.rememberScroll(isAtBottom: true, topRowId: nil)
    #expect(memory.position(ofRoom: roomId) == .bottom)
    await close(repository, task)
  }

  @Test func aSavedPlaceGivenUpGoesToTheNewMessages() async {
    let (viewModel, repository, memory, task, expire) = await openOnSavedPlace()
    let (gate, giveUp) = AsyncStream<Void>.makeStream()
    viewModel.waitForSeekLimit = { _ in for await _ in gate { return } }
    repository.publish([item("$1"), item("$2"), item("$9")])
    await waitUntil { viewModel.heldItems != nil }
    expire.yield()
    await waitUntil { viewModel.seekDeadline != nil }
    #expect(viewModel.unreadTarget == nil)

    giveUp.yield()
    await waitUntil { viewModel.unreadTarget != nil }
    viewModel.rememberScroll(isAtBottom: true, topRowId: nil)

    #expect(viewModel.unreadTarget == divider)
    #expect(memory.position(ofRoom: roomId) == saved)
    await close(repository, task)
  }

  @Test func aReaderWhoScrolledIsNotMovedToTheSavedPlace() async {
    let (viewModel, repository, memory, task, expire) = await openOnSavedPlace()
    repository.publish([item("$9")])
    await waitUntil { viewModel.heldItems != nil }
    expire.yield()
    await waitUntil { viewModel.seekDeadline != nil }

    viewModel.readerMoved()
    viewModel.rememberScroll(isAtBottom: true, topRowId: nil)
    #expect(memory.position(ofRoom: roomId) == .bottom)
    repository.publish([item("$0"), item("$9")])
    for _ in 0..<20 { await Task.yield() }
    #expect(!ids(viewModel).contains("$0"))
    viewModel.listCameToRest()
    await waitUntil { ids(viewModel).contains("$0") }

    #expect(viewModel.restoreTarget == nil)
    await close(repository, task)
  }

  @Test func aRestoreTheViewMissedKeepsTheSavedPlace() async {
    let (viewModel, repository, memory, task, _) = await openOnSavedPlace()
    repository.publish([item("$0"), item("$9")])
    await waitUntil { viewModel.restoreTarget != nil }

    viewModel.restoreMissed()
    viewModel.rememberScroll(isAtBottom: true, topRowId: nil)

    #expect(memory.position(ofRoom: roomId) == saved)
    await close(repository, task)
  }

  enum Engagement: CaseIterable {
    case typing, menu, keyboardOrCover
  }

  @Test(arguments: Engagement.allCases)
  func aReaderWhoTypesOpensAMenuOrLeavesTheScreenIsNotMoved(_ engagement: Engagement) async {
    let (viewModel, repository, memory, task, expire) = await openOnSavedPlace()
    viewModel.waitForMarkRead = { _ in }
    repository.publish([item("$1"), item("$2"), item("$9")])
    await waitUntil { viewModel.heldItems != nil }
    expire.yield()
    await waitUntil { viewModel.seekDeadline != nil }

    switch engagement {
    case .typing: viewModel.composerText = "hi"
    case .menu:
      viewModel.focus = MessageFocus(
        message: message("$9"), position: GroupPosition(isFirst: true, isLast: true),
        isRead: false, album: nil, frame: .zero)
    case .keyboardOrCover: viewModel.readerEngaged()
    }
    #expect(viewModel.listPosition != .seeking)
    repository.publish([item("$0"), item("$1"), item("$2"), item("$9")])
    await waitUntil { ids(viewModel).contains("$0") }
    viewModel.rememberScroll(isAtBottom: true, topRowId: nil)

    #expect(viewModel.restoreTarget == nil)
    #expect(viewModel.unreadTarget == nil)
    #expect(memory.position(ofRoom: roomId) == saved)
    await close(repository, task)
  }

  @Test(arguments: [true, false])
  func withVoiceOverNobodyIsMovedAfterTheHold(isSavedPlace: Bool) async {
    let repository = unread()
    let memory = TimelineScrollMemory()
    if isSavedPlace { memory.remember(saved, ofRoom: roomId) }
    let viewModel = viewModel(repository, memory: memory)
    viewModel.isVoiceOverRunning = { true }
    let (task, expire) = await openWithHold(viewModel, repository)
    repository.publish([item("$9")])
    await waitUntil { viewModel.heldItems != nil }
    expire.yield()
    await waitUntil { viewModel.state != .loading }

    repository.publish([item("$0"), item("$1"), item("$2"), item("$9")])
    await waitUntil { ids(viewModel).contains(divider) }

    #expect(viewModel.seekDeadline == nil)
    #expect(viewModel.restoreTarget == nil)
    #expect(viewModel.unreadTarget == nil)
    #expect(viewModel.showsUnreadPill(isDividerAbove: true))
    await close(repository, task)
  }

  enum Action: CaseIterable {
    case send, drag, scrollDown, engaged, jump
  }

  @Test(arguments: Action.allCases)
  func anActionOfTheReaderDropsTheTarget(_ action: Action) async {
    let repository = unread()
    let viewModel = viewModel(repository)
    let task = await open(viewModel, repository)
    repository.publish([item("$1"), item("$2")])
    await waitUntil { viewModel.restoreTarget != nil }

    switch action {
    case .send: viewModel.sendCount += 1
    case .drag: viewModel.readerMoved()
    case .scrollDown: viewModel.readerChose()
    case .engaged: viewModel.readerEngaged()
    case .jump: await viewModel.jump(toEvent: "$2")
    }

    #expect(viewModel.restoreTarget == nil)
    await close(repository, task)
  }

  @Test func aJumpToADateEndsTheSearchBeforeItPages() async {
    let (viewModel, repository, _, task, expire) = await openOnSavedPlace()
    repository.publish([item("$9")])
    await waitUntil { viewModel.heldItems != nil }
    expire.yield()
    await waitUntil { viewModel.seekDeadline != nil }

    let jump = Task { await viewModel.jump(toDate: .distantPast) }
    await waitUntil { viewModel.listPosition != .seeking }
    repository.publish([item("$0"), item("$9")])
    await waitUntil { ids(viewModel).contains("$0") }

    #expect(viewModel.restoreTarget == nil)
    jump.cancel()
    await close(repository, task)
    await jump.value
  }

  @Test(arguments: [true, false])
  func aSavedPlaceThatIsNotThereAtTheStartIsForgotten(isFoundOutLate: Bool) async {
    let (viewModel, repository, memory, task, expire) = await openOnSavedPlace()
    let start = TimelineItem(id: "start", kind: .timelineStart)
    if isFoundOutLate {
      repository.publish([item("$9")])
      await waitUntil { viewModel.heldItems != nil }
      expire.yield()
      await waitUntil { viewModel.seekDeadline != nil }
    }

    repository.publish([start, item("$9")])
    await waitUntil { memory.position(ofRoom: roomId) == .bottom }

    #expect(viewModel.restoreTarget == nil)
    #expect(viewModel.listPosition != .seeking)
    await close(repository, task)
  }

  @Test func aSavedPlaceThatTimedOutIsNotSoughtAfterTheHoldAgain() async {
    let memory = TimelineScrollMemory()
    memory.remember(saved, ofRoom: roomId)
    let first = unread()
    let opened = viewModel(first, memory: memory)
    let (gate, giveUp) = AsyncStream<Void>.makeStream()
    opened.waitForSeekLimit = { _ in for await _ in gate { return } }
    let (firstTask, expireFirst) = await openWithHold(opened, first)
    first.publish([item("$9")])
    await waitUntil { opened.heldItems != nil }
    expireFirst.yield()
    await waitUntil { opened.seekDeadline != nil }
    giveUp.yield()
    await waitUntil { opened.listPosition != .seeking }
    await close(first, firstTask)
    #expect(memory.position(ofRoom: roomId) == saved)

    let again = unread()
    let reopened = viewModel(again, memory: memory)
    let (secondTask, expireSecond) = await openWithHold(reopened, again)
    again.publish([item("$1"), item("$2"), item("$9")])
    await waitUntil { reopened.heldItems != nil }
    expireSecond.yield()
    await waitUntil { reopened.restoreTarget != nil }

    #expect(reopened.restoreTarget == divider)
    #expect(reopened.listPosition != .seeking)
    #expect(memory.hasTimedOut("$0", ofRoom: roomId))
    reopened.readerMoved()
    reopened.rememberScroll(isAtBottom: true, topRowId: nil)
    #expect(!memory.hasTimedOut("$0", ofRoom: roomId))
    await close(again, secondTask)
  }

  enum SearchEnd: CaseIterable {
    case leave, cover, coverAndReturn, background, timeout, action, reaction, drag
  }

  @Test(arguments: SearchEnd.allCases)
  func noReceiptLeavesForAFirstUnreadThatWasNeverOnScreen(_ end: SearchEnd) async {
    let repository = unread()
    let viewModel = viewModel(repository)
    viewModel.waitForMarkRead = { _ in }
    let (gate, giveUp) = AsyncStream<Void>.makeStream()
    viewModel.waitForSeekLimit = { _ in for await _ in gate { return } }
    let (task, expire) = await openWithHold(viewModel, repository)
    repository.publish([item("$9")])
    await waitUntil { viewModel.heldItems != nil }
    expire.yield()
    await waitUntil { viewModel.seekDeadline != nil }

    switch end {
    case .leave, .cover: viewModel.chatWasCovered()
    case .coverAndReturn:
      viewModel.chatWasCovered()
      viewModel.scheduleMarkRead()
    case .background:
      viewModel.isSceneActive = false
      viewModel.isSceneActive = true
    case .timeout:
      giveUp.yield()
      await waitUntil { viewModel.listPosition != .seeking }
    case .action: viewModel.readerEngaged()
    case .reaction: await viewModel.toggleReaction("👍", on: message("$9"))
    case .drag:
      viewModel.readerMoved()
      viewModel.listCameToRest()
    }
    if end != .leave {
      repository.publish([item("$1"), item("$2"), item("$9")])
      await waitUntil { ids(viewModel).contains(divider) }
    }
    for _ in 0..<20 { await Task.yield() }
    #expect(!repository.calls.contains(.markAsRead))
    if end == .cover { #expect(viewModel.unreadTarget == nil) }

    await close(repository, task)

    #expect(!repository.calls.contains(.markAsRead))
  }

  enum OwnWayToTheNewest: CaseIterable {
    case restAtBottom, downArrow, send
  }

  @Test(arguments: OwnWayToTheNewest.allCases)
  func afterTheSearchTheReaderWhoGoesToTheNewestMarksTheChatRead(_ way: OwnWayToTheNewest) async {
    let repository = unread()
    let viewModel = viewModel(repository)
    viewModel.waitForMarkRead = { _ in }
    let (gate, giveUp) = AsyncStream<Void>.makeStream()
    viewModel.waitForSeekLimit = { _ in for await _ in gate { return } }
    let (task, expire) = await openWithHold(viewModel, repository)
    repository.publish([item("$9")])
    await waitUntil { viewModel.heldItems != nil }
    expire.yield()
    await waitUntil { viewModel.seekDeadline != nil }
    giveUp.yield()
    await waitUntil { viewModel.listPosition != .seeking }
    for _ in 0..<20 { await Task.yield() }
    #expect(!repository.calls.contains(.markAsRead))

    switch way {
    case .restAtBottom: await viewModel.readerSettledAtBottom()
    case .downArrow: viewModel.showNewest()
    case .send: viewModel.sendCount += 1
    }

    await waitUntil { repository.calls.contains(.markAsRead) }
    await close(repository, task)
  }

  @Test func withVoiceOverThePlacedListHoldsNoReceipt() async {
    let repository = unread()
    let viewModel = viewModel(repository)
    viewModel.waitForMarkRead = { _ in }
    viewModel.isVoiceOverRunning = { true }
    let (task, expire) = await openWithHold(viewModel, repository)
    repository.publish([item("$9")])
    await waitUntil { viewModel.heldItems != nil }
    #expect(!repository.calls.contains(.markAsRead))

    expire.yield()

    await waitUntil { repository.calls.contains(.markAsRead) }
    await close(repository, task)
  }

  @Test(arguments: [true, false])
  func anActionThatEndsATargetKeepsFollowingOnlyAtTheBottom(isAtBottom: Bool) async {
    let repository = unread()
    let viewModel = viewModel(repository)
    let task = await open(viewModel, repository)
    repository.publish([item("$1"), item("$2")])
    await waitUntil { viewModel.restoreTarget != nil }

    viewModel.isListAtBottom = isAtBottom
    viewModel.readerEngaged()

    #expect(viewModel.listPosition.allows(.followNewest, isAtBottom: true) == isAtBottom)
    await close(repository, task)
  }

  @Test func aRestAtTheBottomFollowsTheNewestAgain() async {
    let repository = unread()
    let viewModel = viewModel(repository)
    let task = await open(viewModel, repository)
    repository.publish([item("$1"), item("$2")])
    await waitUntil { viewModel.restoreTarget != nil }
    viewModel.readerEngaged()
    #expect(!viewModel.listPosition.allows(.followNewest, isAtBottom: true))

    await viewModel.readerSettledAtBottom()

    #expect(viewModel.listPosition.allows(.followNewest, isAtBottom: true))
    await close(repository, task)
  }

  private var room: [TimelineItem] { (1...6).map { item("$\($0)") } }
  private var tail: [TimelineItem] { (5...6).map { item("$\($0)") } }
  private let second = TimelineScrollMemory.Position.message(eventId: "$2", offset: 0)

  private func openReadingTheSecondMessage(isAtBottom: Bool = false) async -> (
    RoomViewModel, FakeTimelineRepository, TimelineScrollMemory, Task<Void, Never>,
    AsyncStream<Void>.Continuation
  ) {
    let repository = FakeTimelineRepository()
    let memory = TimelineScrollMemory()
    let viewModel = viewModel(repository, memory: memory)
    let (gate, giveUp) = AsyncStream<Void>.makeStream()
    viewModel.waitForSeekLimit = { _ in for await _ in gate { return } }
    let task = await open(viewModel, repository)
    repository.publish(room)
    await waitUntil { ids(viewModel).count >= 6 }
    viewModel.readerMoved()
    viewModel.rememberScroll(isAtBottom: isAtBottom, topRowId: "$2")
    return (viewModel, repository, memory, task, giveUp)
  }

  @Test func aPlaceWhoseRowsLeftIsSoughtAndShownAgain() async {
    let (viewModel, repository, memory, task, _) = await openReadingTheSecondMessage()

    repository.publish(tail)
    await waitUntil { viewModel.listPosition == .seeking }
    viewModel.rememberScroll(isAtBottom: true, topRowId: nil)
    repository.publish(room)
    await waitUntil { viewModel.restoreTarget != nil }

    #expect(viewModel.restoreTarget == "$2")
    #expect(memory.position(ofRoom: roomId) == second)
    await close(repository, task)
  }

  @Test func rowsThatNeverComeBackEndTheSearchAndKeepThePlace() async {
    let (viewModel, repository, memory, task, giveUp) = await openReadingTheSecondMessage()
    repository.publish(tail)
    await waitUntil { viewModel.seekDeadline != nil }

    giveUp.yield()
    await waitUntil { viewModel.listPosition != .seeking }
    viewModel.rememberScroll(isAtBottom: true, topRowId: nil)
    repository.publish([item("$6")])
    await waitUntil { ids(viewModel) == ["$6"] }

    #expect(viewModel.listPosition == .newest(keepsStored: true))
    #expect(memory.position(ofRoom: roomId) == second)
    #expect(!memory.hasTimedOut("$2", ofRoom: roomId))
    await close(repository, task)
  }

  @Test func aReaderAtTheBottomSeeksNothingWhenRowsLeave() async {
    let (viewModel, repository, _, task, _) = await openReadingTheSecondMessage(isAtBottom: true)

    repository.publish(tail)
    await waitUntil { ids(viewModel) == ["$5", "$6"] }

    #expect(viewModel.listPosition == .reader)
    await close(repository, task)
  }

  @Test func aRedactedRowIsNotALostPlace() async {
    let (viewModel, repository, _, task, _) = await openReadingTheSecondMessage()
    var redacted = room
    redacted[1] = TimelineItem(
      id: "$2",
      kind: .message(
        TimelineMessage(
          eventId: "$2", senderId: "@bob:example.org", senderName: "Bob", isOwn: false,
          date: date, body: .redacted)))

    repository.publish(redacted)
    await waitUntil { viewModel.state == .loaded(redacted) }

    #expect(viewModel.listPosition == .reader)
    await close(repository, task)
  }

  @Test func rowsThatLeaveTwiceAreSoughtTwice() async {
    let (viewModel, repository, _, task, _) = await openReadingTheSecondMessage()
    repository.publish(tail)
    await waitUntil { viewModel.listPosition == .seeking }
    repository.publish(room)
    await waitUntil { viewModel.restoreTarget != nil }
    viewModel.restoreSettled(isAtBottom: false)

    repository.publish(tail)
    await waitUntil { viewModel.listPosition == .seeking }
    repository.publish(room)
    await waitUntil { viewModel.restoreTarget != nil }

    #expect(viewModel.restoreTarget == "$2")
    await close(repository, task)
  }

  @Test func theReceiptLeavesOnceTheFirstUnreadWasOnScreen() async {
    let repository = unread()
    let viewModel = viewModel(repository)
    viewModel.waitForMarkRead = { _ in }
    let task = await open(viewModel, repository)
    repository.publish([item("$1"), item("$2")])
    await waitUntil { viewModel.restoreTarget != nil }
    for _ in 0..<20 { await Task.yield() }
    #expect(!repository.calls.contains(.markAsRead))

    viewModel.firstUnreadShown()

    await waitUntil { repository.calls.contains(.markAsRead) }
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

  @Test func aRememberedMessageThatIsNotLoadedOpensAtTheNewMessages() async {
    let repository = unread()
    let memory = TimelineScrollMemory()
    memory.remember(.message(eventId: "$0"), ofRoom: "!room:example.org")
    let viewModel = viewModel(repository, memory: memory)
    viewModel.waitForMarkRead = { _ in }
    viewModel.rowsClock = ImmediateClock()
    let task = await open(viewModel, repository)

    repository.publish([item("$1"), item("$2"), item("$8"), item("$9")])
    await waitUntil { viewModel.restoreTarget != nil }

    #expect(viewModel.restoreTarget == divider)
    #expect(
      repository.calls.filter { $0 == .loadOlder }.count == RoomViewModel.maxPagesToSavedPlace)
    await close(repository, task)
  }

  @Test func aRememberedMessageThatPagingLoadsWins() async {
    let repository = unread()
    let memory = TimelineScrollMemory()
    memory.remember(.message(eventId: "$0"), ofRoom: "!room:example.org")
    let viewModel = viewModel(repository, memory: memory)
    let task = await open(viewModel, repository)

    repository.publish([item("$9")])
    await waitUntil { repository.calls.contains(.loadOlder) }
    #expect(viewModel.state == .loading)
    #expect(!repository.calls.contains(.markAsRead))
    repository.publish([item("$0"), item("$1"), item("$2"), item("$9")])
    await waitUntil { viewModel.restoreTarget != nil }

    #expect(viewModel.restoreTarget == "$0")
    await close(repository, task)
  }

  @Test(arguments: [true, false])
  func aRememberedMessageOlderThanTheFirstPageIsPagedToWhenAllIsRead(hasReadPosition: Bool) async {
    let repository = FakeTimelineRepository()
    repository.position = hasReadPosition ? position("$9", isAllRead: true) : nil
    let memory = TimelineScrollMemory()
    memory.remember(.message(eventId: "$0"), ofRoom: "!room:example.org")
    let viewModel = viewModel(repository, memory: memory)
    let task = await open(viewModel, repository)

    repository.publish([item("$8"), item("$9")])
    await waitUntil { repository.calls.contains(.loadOlder) }
    #expect(viewModel.state == .loading)
    repository.publish([item("$0"), item("$8"), item("$9")])
    await waitUntil { viewModel.restoreTarget != nil }

    #expect(viewModel.restoreTarget == "$0")
    await close(repository, task)
  }

  @Test func aRememberedMessageOutOfReachOpensOnTheNewestWhenAllIsRead() async {
    let repository = FakeTimelineRepository()
    repository.position = position("$9", isAllRead: true)
    let memory = TimelineScrollMemory()
    memory.remember(.message(eventId: "$0"), ofRoom: "!room:example.org")
    let viewModel = viewModel(repository, memory: memory)
    viewModel.rowsClock = ImmediateClock()
    let task = await open(viewModel, repository)

    repository.publish([item("$8"), item("$9")])
    await waitUntil { viewModel.state != .loading }

    #expect(viewModel.restoreTarget == nil)
    #expect(
      repository.calls.filter { $0 == .loadOlder }.count == RoomViewModel.maxPagesToSavedPlace)
    await close(repository, task)
  }

  @Test func aMessageLinkDoesNotPageForTheRememberedMessage() async {
    let repository = unread()
    let memory = TimelineScrollMemory()
    memory.remember(.message(eventId: "$0"), ofRoom: "!room:example.org")
    let viewModel = viewModel(repository, memory: memory)
    viewModel.pendingEventId = "$3"
    let task = await open(viewModel, repository)

    repository.publish([item("$1"), item("$2"), item("$3")])
    await waitUntil { viewModel.scrollTarget != nil }

    #expect(viewModel.scrollTarget == "$3")
    #expect(!repository.calls.contains(.loadOlder))
    await close(repository, task)
  }

  @Test func anEmptyFirstListKeepsTheSpinnerAndPagesOnce() async {
    let repository = unread()
    let memory = TimelineScrollMemory()
    memory.remember(.message(eventId: "$0"), ofRoom: "!room:example.org")
    let viewModel = viewModel(repository, memory: memory)
    let task = await open(viewModel, repository)

    repository.publish([])
    await waitUntil { viewModel.heldItems != nil }
    #expect(viewModel.state == .loading)
    #expect(!repository.calls.contains(.loadOlder))
    repository.publish([item("$9")])
    await waitUntil { repository.calls.contains(.loadOlder) }
    repository.publish([item("$0"), item("$9")])
    await waitUntil { viewModel.restoreTarget != nil }

    #expect(viewModel.restoreTarget == "$0")
    #expect(repository.calls.filter { $0 == .loadOlder }.count == 1)
    await close(repository, task)
  }

  @Test func aGifRuleThatAnswersLateDoesNotAskForASecondPage() async {
    let repository = unread()
    let (gate, answer) = AsyncStream<Void>.makeStream()
    repository.beforeGifRule = { for await _ in gate { return } }
    let viewModel = viewModel(repository)
    let clock = TestClock()
    viewModel.rowsClock = clock
    let task = await open(viewModel, repository)
    repository.publish([item("$9")])
    await waitUntil { clock.sleeperCount == 1 }
    let generation = viewModel.rowsGeneration
    #expect(viewModel.gifsOff)

    answer.yield()
    await waitUntil { !viewModel.gifsOff }

    #expect(viewModel.rowsGeneration == generation)
    repository.publish([item("$1"), item("$2"), item("$9")])
    await waitUntil { viewModel.restoreTarget != nil }
    #expect(repository.calls.filter { $0 == .loadOlder }.count == 1)
    await close(repository, task)
  }

  @Test(arguments: [true, false])
  func theRememberedPlaceSurvivesMessagesThatComeAfterTheLimit(holdsItAtOnce: Bool) async {
    let repository = unread()
    let memory = TimelineScrollMemory()
    memory.remember(.message(eventId: "$0"), ofRoom: "!room:example.org")
    let viewModel = viewModel(repository, memory: memory)
    viewModel.waitForMarkRead = { _ in }
    let (gate, expire) = AsyncStream<Void>.makeStream()
    viewModel.waitForUnreadLimit = { _ in for await _ in gate { return } }
    let task = await open(viewModel, repository)
    repository.publish([])
    await waitUntil { viewModel.heldItems != nil }
    expire.yield()
    await waitUntil { viewModel.state == .loaded([]) }

    if !holdsItAtOnce {
      repository.publish([item("$9")])
      await waitUntil { ids(viewModel).contains("$9") }
    }
    repository.publish([item("$0"), item("$1"), item("$2"), item("$9")])
    await waitUntil { viewModel.restoreTarget != nil }

    #expect(viewModel.restoreTarget == "$0")
    for _ in 0..<20 { await Task.yield() }
    #expect(!repository.calls.contains(.markAsRead))
    await close(repository, task)
  }

  @Test func theBottomReleasesTheReceiptOnlyAfterThePlaceIsRestored() async {
    let repository = unread()
    let memory = TimelineScrollMemory()
    memory.remember(.message(eventId: "$0"), ofRoom: "!room:example.org")
    let viewModel = viewModel(repository, memory: memory)
    viewModel.waitForMarkRead = { _ in }
    let task = await open(viewModel, repository)
    repository.publish([item("$0"), item("$1"), item("$2")])
    await waitUntil { viewModel.restoreTarget != nil }

    viewModel.isFollowingLive = false
    viewModel.isFollowingLive = true
    viewModel.restoreSettled(isAtBottom: false)
    for _ in 0..<20 { await Task.yield() }
    #expect(!repository.calls.contains(.markAsRead))

    viewModel.restoreSettled(isAtBottom: true)
    await waitUntil { repository.calls.contains(.markAsRead) }

    #expect(viewModel.unreachedCount == 0)
    await close(repository, task)
  }

  @Test(arguments: [true, false])
  func aRememberedPlaceAboveNewMessagesSendsNoReceiptUntilTheyAreReached(isPagedTo: Bool) async {
    let repository = unread()
    let memory = TimelineScrollMemory()
    memory.remember(.message(eventId: "$0"), ofRoom: "!room:example.org")
    let viewModel = viewModel(repository, memory: memory)
    viewModel.waitForMarkRead = { _ in }
    let task = await open(viewModel, repository)

    if isPagedTo {
      repository.publish([item("$9")])
      await waitUntil { repository.calls.contains(.loadOlder) }
    }
    repository.publish([item("$0"), item("$1"), item("$2"), item("$9")])
    await waitUntil { viewModel.restoreTarget != nil }

    #expect(viewModel.restoreTarget == "$0")
    #expect(viewModel.unreachedCount == 2)
    for _ in 0..<20 { await Task.yield() }
    #expect(!repository.calls.contains(.markAsRead))

    viewModel.firstUnreadShown()
    await viewModel.readerSettledAtBottom()
    await waitUntil { repository.calls.contains(.markAsRead) }

    #expect(viewModel.unreachedCount == 0)
    await close(repository, task)
  }

  @Test func closingAboveNewMessagesSendsNoReceipt() async {
    let repository = unread()
    let memory = TimelineScrollMemory()
    memory.remember(.message(eventId: "$0"), ofRoom: "!room:example.org")
    let viewModel = viewModel(repository, memory: memory)
    let task = await open(viewModel, repository)

    repository.publish([item("$0"), item("$1"), item("$2")])
    await waitUntil { viewModel.restoreTarget != nil }
    await close(repository, task)

    #expect(!repository.calls.contains(.markAsRead))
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

  private func receiptCalls(position: ReadPosition?) async -> [FakeTimelineRepository.Call] {
    let repository = FakeTimelineRepository()
    repository.position = position
    let viewModel = viewModel(repository)
    viewModel.waitForMarkRead = { _ in }
    let task = await open(viewModel, repository)
    repository.publish([item("$1"), item("$2")])
    await waitUntil { ids(viewModel).contains("$2") }
    viewModel.firstUnreadShown()
    await waitUntil { repository.calls.contains(.markAsRead) }
    await close(repository, task)
    return repository.calls.filter { $0 != .loadOlder }
  }

  @Test func receiptsAreSentAsBefore() async {
    let without = await receiptCalls(position: nil)
    let with = await receiptCalls(position: position("$1"))

    #expect(with == without)
    #expect(with.filter { $0 == .markAsRead }.count == 2)
  }

  @Test func aLiveReplyInAReadThreadGetsNoDivider() async {
    let repository = FakeTimelineRepository()
    repository.position = position("$2", at: 2)
    let viewModel = viewModel(repository, threadRootId: "$1")
    viewModel.now = { [date] in date.addingTimeInterval(5) }
    let task = await open(viewModel, repository)
    repository.publish([item("$1"), item("$2")])
    await waitUntil { viewModel.state != .loading }

    repository.publish([item("$1"), item("$2"), item("$9")])
    await waitUntil { ids(viewModel).contains("$9") }

    #expect(!ids(viewModel).contains(divider))
    await close(repository, task)
  }

  @Test func aLiveMessageAfterOnlyBlockedUnreadGetsNoDivider() async {
    let repository = unread()
    let viewModel = viewModel(repository)
    viewModel.blockedUserId = "@eve:example.org"
    viewModel.now = { [date] in date.addingTimeInterval(5) }
    let task = await open(viewModel, repository)
    repository.publish([item("$1"), item("$2", sender: "@eve:example.org")])
    await waitUntil { viewModel.state != .loading }

    repository.publish([item("$1"), item("$2", sender: "@eve:example.org"), item("$9")])
    await waitUntil { ids(viewModel).contains("$9") }

    #expect(!ids(viewModel).contains(divider))
    await close(repository, task)
  }

  @Test func leavingWhileHeldSendsNoReceipt() async {
    let repository = unread()
    let viewModel = viewModel(repository)
    viewModel.waitForMarkRead = { _ in }
    let task = await open(viewModel, repository)
    repository.publish([item("$9")])
    await waitUntil { viewModel.heldItems != nil }
    viewModel.isSceneActive = false
    viewModel.isSceneActive = true

    await close(repository, task)

    #expect(!repository.calls.contains(.markAsRead))
  }

  @Test(arguments: [true, false])
  func aChatLeftAtTheBottomOpensAtWhatArrivedSince(isSameViewModel: Bool) async {
    let repository = FakeTimelineRepository()
    let memory = TimelineScrollMemory()
    var viewModel = viewModel(repository, memory: memory)
    let first = await open(viewModel, repository)
    repository.publish([item("$1")])
    await waitUntil { viewModel.state != .loading }
    viewModel.rememberScroll(isAtBottom: true, topRowId: nil)
    await close(repository, first)
    viewModel.leaveChat()
    if !isSameViewModel { viewModel = self.viewModel(repository, memory: memory) }
    repository.position = position("$1")

    let reopened = viewModel
    let second = Task { await reopened.start() }
    await waitUntil { repository.calls.filter { $0 == .open }.count == 2 }
    repository.publish([item("$1"), item("$2")])
    await waitUntil { reopened.restoreTarget != nil }

    #expect(reopened.restoreTarget == divider)
    await close(repository, second)
  }

  @Test(arguments: [true, false])
  func aChatLeftAtTheBottomWithNothingNewOpensThere(isSameViewModel: Bool) async {
    let repository = FakeTimelineRepository()
    let memory = TimelineScrollMemory()
    var viewModel = viewModel(repository, memory: memory)
    let first = await open(viewModel, repository)
    repository.publish([item("$1")])
    await waitUntil { viewModel.state != .loading }
    viewModel.rememberScroll(isAtBottom: true, topRowId: nil)
    await close(repository, first)
    viewModel.leaveChat()
    if !isSameViewModel { viewModel = self.viewModel(repository, memory: memory) }

    let reopened = viewModel
    let second = Task { await reopened.start() }
    await waitUntil { repository.calls.filter { $0 == .open }.count == 2 }
    repository.publish([item("$1"), item("$2")])
    await waitUntil { ids(reopened) == ["$1", "$2"] }

    #expect(reopened.restoreTarget == nil)
    await close(repository, second)
  }

  @Test func aRedactedFirstUnreadIsPassedOver() async {
    let repository = unread()
    let viewModel = viewModel(repository)
    let task = await open(viewModel, repository)
    let redacted = TimelineItem(
      id: "$2",
      kind: .message(
        TimelineMessage(
          eventId: "$2", senderId: "@bob:example.org", senderName: "Bob", isOwn: false,
          date: date.addingTimeInterval(2), body: .redacted)))

    repository.publish([item("$1"), redacted, item("$3")])
    await waitUntil { viewModel.state != .loading }

    #expect(ids(viewModel) == ["$1", "$2", divider, "$3"])
    #expect(viewModel.unread.count == 1)
    await close(repository, task)
  }

  @Test func aGapResetDropsTheDividerAndPagingBringsItBack() async {
    let repository = unread()
    let viewModel = viewModel(repository)
    let task = await open(viewModel, repository)
    repository.publish([item("$1"), item("$2")])
    await waitUntil { viewModel.unread.count == 1 }

    repository.publish([item("$8")])
    await waitUntil { ids(viewModel) == ["$8"] }
    #expect(viewModel.unread.count == 0)
    #expect(!viewModel.showsUnreadPill(isDividerAbove: true))

    repository.publish([item("$1"), item("$2"), item("$8")])
    await waitUntil { viewModel.unread.count == 2 }
    #expect(ids(viewModel) == ["$1", divider, "$2", "$8"])
    await close(repository, task)
  }

  @Test func aJumpDuringTheHoldWins() async {
    let repository = unread()
    let viewModel = viewModel(repository)
    let task = await open(viewModel, repository)
    repository.publish([item("$9")])
    await waitUntil { viewModel.heldItems != nil }

    await viewModel.jump(toEvent: "$9")

    #expect(viewModel.scrollTarget == "$9")
    #expect(viewModel.restoreTarget == nil)
    #expect(viewModel.state != .loading)
    await close(repository, task)
  }

  @Test func offlineNothingIsHeld() async {
    let repository = FakeTimelineRepository()
    repository.position = position("$1", isOffline: true)
    let viewModel = viewModel(repository)
    let task = await open(viewModel, repository)

    repository.publish([item("$9")])
    await waitUntil { viewModel.state != .loading }

    #expect(!repository.calls.contains(.loadOlder))
    await close(repository, task)
  }

  @Test func aPositionThatIsNoRowIsFoundByItsTime() async {
    let repository = unread(after: "$reaction")
    let viewModel = viewModel(repository)
    let task = await open(viewModel, repository)

    repository.publish([item("$1"), item("$2")])
    await waitUntil { viewModel.restoreTarget != nil }

    #expect(ids(viewModel) == ["$1", divider, "$2"])
    await close(repository, task)
  }

  @Test func aPositionThatCannotBePlacedShowsNoPill() async {
    let repository = FakeTimelineRepository()
    repository.position = ReadPosition(eventId: "$reaction")
    let viewModel = viewModel(repository)
    viewModel.rowsClock = ImmediateClock()
    let task = await open(viewModel, repository)

    repository.publish([item("$9")])
    await waitUntil { viewModel.state != .loading }

    #expect(!viewModel.showsUnreadPill(isDividerAbove: true))
    await close(repository, task)
  }

  @Test func theSearchStopsWhenTheReaderMoves() async {
    let repository = unread()
    let viewModel = viewModel(repository)
    viewModel.rowsClock = ImmediateClock()
    let task = await open(viewModel, repository)
    repository.publish([item("$9")])
    await waitUntil { viewModel.state != .loading }
    viewModel.rowsClock = TestClock()
    let pages = { repository.calls.filter { $0 == .loadOlder }.count }
    let loaded = pages()

    let tap = Task { await viewModel.showFirstUnread() }
    await waitUntil { pages() > loaded }
    viewModel.readerMoved()
    repository.publish([item("$1"), item("$2"), item("$9")])
    await tap.value

    #expect(viewModel.unreadTarget == nil)
    await close(repository, task)
  }

  @Test func aThreadWaitsForItsRepliesBeforeItDecides() async {
    let repository = FakeTimelineRepository()
    repository.position = position("$3", at: 3)
    let viewModel = viewModel(repository, threadRootId: "$1")
    let task = await open(viewModel, repository)
    repository.publish([item("$1")])
    await waitUntil { viewModel.heldItems != nil }

    repository.publish([item("$1"), item("$2"), item("$3"), item("$4")])
    await waitUntil { viewModel.restoreTarget != nil }

    #expect(ids(viewModel) == ["$1", "$2", "$3", divider, "$4"])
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

  @Test(arguments: [nil, "$1"] as [String?], [nil, "$1"] as [String?])
  func aMessageSyncedAfterAReadOpenGetsTheDivider(threadRootId: String?, link: String?) async {
    let repository = FakeTimelineRepository()
    repository.position = position("$1", isAllRead: true)
    let viewModel = viewModel(repository, threadRootId: threadRootId)
    viewModel.now = { [date] in date.addingTimeInterval(5) }
    viewModel.pendingEventId = link
    let task = await open(viewModel, repository)

    repository.publish([item("$1")])
    await waitUntil { viewModel.state != .loading }
    #expect(!ids(viewModel).contains(divider))

    repository.publish([item("$1"), item("$2")])
    await waitUntil { ids(viewModel).contains("$2") }
    #expect(ids(viewModel) == ["$1", divider, "$2"])

    repository.publish([item("$1"), item("$2"), item("$9")])
    await waitUntil { ids(viewModel).contains("$9") }

    #expect(ids(viewModel) == ["$1", divider, "$2", "$9"])
    #expect(viewModel.restoreTarget == nil)
    await waitUntil { viewModel.scrollTarget == link }
    #expect(!repository.calls.contains(.loadOlder))
    await close(repository, task)
  }

  @Test func nothingUnreadLeavesAnOldFullyReadMarkerAlone() async {
    let repository = FakeTimelineRepository()
    repository.position = position("$3", at: 3, isAllRead: true)
    let viewModel = viewModel(repository)
    viewModel.now = { [date] in date.addingTimeInterval(5) }
    let task = await open(viewModel, repository)

    repository.publish([item("$1"), marker, item("$2"), item("$3")])
    await waitUntil { viewModel.state != .loading }
    #expect(ids(viewModel) == ["$1", "$2", "$3"])

    repository.publish([item("$1"), marker, item("$2"), item("$3"), item("$4")])
    await waitUntil { ids(viewModel).contains("$4") }

    #expect(ids(viewModel) == ["$1", "$2", "$3", divider, "$4"])
    #expect(viewModel.restoreTarget == nil)
    await close(repository, task)
  }
}
