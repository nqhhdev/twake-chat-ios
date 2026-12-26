import ChatListTestSupport
import Domain
import DomainTestSupport
import Foundation
import Testing

@testable import ChatList

private final class ManualClock: Clock, @unchecked Sendable {
  struct Instant: InstantProtocol {
    var offset: Duration
    func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
    func duration(to other: Instant) -> Duration { other.offset - offset }
    static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
  }

  private let fired: AsyncStream<Void>
  private let fire: AsyncStream<Void>.Continuation

  private let lock = NSLock()
  private var count = 0
  var sleeps: Int { lock.withLock { count } }
  private var deadlines: [Duration] = []
  var waits: [Duration] { lock.withLock { deadlines } }

  init() { (fired, fire) = AsyncStream<Void>.makeStream() }

  var now: Instant { Instant(offset: .zero) }
  var minimumResolution: Duration { .zero }

  func timeOut() { fire.yield() }

  func sleep(until deadline: Instant, tolerance: Duration?) async throws {
    lock.withLock {
      count += 1
      deadlines.append(deadline.offset)
    }
    for await _ in fired { return }
    throw CancellationError()
  }
}

private func elapsed() -> ManualClock {
  let clock = ManualClock()
  clock.timeOut()
  return clock
}

private func room(_ index: Int, name: String? = nil, unread: Int = 0) -> RoomSummary {
  RoomSummary(
    id: "!\(index):example.org", name: name ?? "Room \(index)", lastMessageText: nil,
    lastMessageSender: nil, lastActivity: Date(timeIntervalSince1970: Double(10_000 - index)),
    unreadCount: unread)
}

@MainActor
struct OlderRoomsTests {
  private let all = (0..<1000).map { index in
    index == 901
      ? RoomSummary(
        id: "!901:example.org", name: "Old Team", lastMessageText: nil, lastMessageSender: nil,
        lastActivity: nil, isSpace: true)
      : room(index, name: index == 900 ? "Old Harbour" : nil)
  }

  private func started(
    loaded: Int = RoomListPage.size, search: (any RoomSearchRepository)? = nil,
    spaces: (any SpacesRepository)? = nil
  ) async -> (ChatListViewModel, FakeRoomListRepository, Task<Void, Never>) {
    let repository = FakeRoomListRepository()
    repository.known = all
    let viewModel = ChatListViewModel(
      repository: repository, spaces: spaces, messageSearch: search, logOut: { true })
    let task = Task { await viewModel.start() }
    await waitUntil { repository.isStarted }
    repository.send(Array(all.prefix(loaded)))
    await waitUntil { viewModel.loadedRooms.count == loaded }
    return (viewModel, repository, task)
  }

  private func stop(_ repository: FakeRoomListRepository, _ task: Task<Void, Never>) async {
    repository.finish()
    await task.value
  }

  @Test func anOlderChatFoundBySearchIsOneNextAndPreviousCanOpen() async {
    let (viewModel, repository, task) = await started()
    viewModel.query = "Old Harbour"
    let search = Task { await viewModel.searchOlderRooms(clock: elapsed()) }
    await waitUntil { !viewModel.visibleRooms.isEmpty }
    #expect(viewModel.shownChatIds == ["!900:example.org"])
    #expect(viewModel.shownChats.map(\.name) == ["Old Harbour"])
    #expect(!viewModel.loadedRooms.contains { $0.id == "!900:example.org" })
    search.cancel()
    await stop(repository, task)
  }

  @Test func nameSearchFindsARoomBeyondTheLoadedPage() async {
    let (viewModel, repository, task) = await started()
    viewModel.query = "harbour"
    let search = Task { await viewModel.searchOlderRooms(clock: elapsed()) }
    await waitUntil { !viewModel.visibleRooms.isEmpty }
    #expect(viewModel.visibleRooms.map(\.id) == [all[900].id])
    #expect(viewModel.allJoinedRooms.count == RoomListPage.size)
    search.cancel()
    viewModel.query = ""
    #expect(viewModel.visibleRooms.count == RoomListPage.size)
    await stop(repository, task)
  }

  @Test func resultsOfAnOlderQueryNeverShow() async {
    let (viewModel, repository, task) = await started()
    viewModel.query = "harbour"
    let search = Task { await viewModel.searchOlderRooms(clock: elapsed()) }
    await waitUntil { !viewModel.visibleRooms.isEmpty }
    viewModel.query = "Room 95"
    repository.publish([all[900]], forQuery: "harbour")
    await search.value
    #expect(!viewModel.visibleRooms.contains { $0.id == all[900].id })
    await stop(repository, task)
  }

  @Test func anAccountWithFewRoomsAsksForNothingMore() async {
    let (viewModel, repository, task) = await started(loaded: 10)
    viewModel.query = "harbour"
    await viewModel.searchOlderRooms(clock: elapsed())
    viewModel.selectFolder(Folder(name: "Work"))
    await viewModel.folderPaging?.value
    #expect(repository.nameQueries.isEmpty)
    #expect(repository.loadMoreCount == 0)
    await stop(repository, task)
  }

  @Test func aSelectedFolderPagesUntilTheListStopsGrowing() async {
    let (viewModel, repository, task) = await started()
    viewModel.folderState = FolderState(saved: [Folder(name: "Work")])
    viewModel.selectFolder(Folder(name: "Work"))
    await viewModel.folderPaging?.value
    #expect(repository.loadMoreCount == 1)
    repository.send(Array(all.prefix(400)))
    await waitUntil { viewModel.loadedRooms.count == 400 }
    await viewModel.folderPaging?.value
    #expect(repository.loadMoreCount == 2)
    let renamed = Array(all.prefix(399)) + [room(399, name: "Renamed")]
    repository.send(renamed)
    await waitUntil { viewModel.loadedRooms.last?.name == "Renamed" }
    await viewModel.folderPaging?.value
    #expect(repository.loadMoreCount == 2)
    await stop(repository, task)
  }

  @Test func theQuickSwitcherFindsARoomBeyondTheLoadedPage() async {
    let (viewModel, repository, task) = await started()
    let switcher = QuickSwitcherViewModel(list: viewModel) { _ in }
    switcher.query = "harbour"
    #expect(switcher.chats.isEmpty)
    let search = Task { await switcher.searchOlderRooms(clock: elapsed()) }
    await waitUntil { !switcher.chats.isEmpty }
    #expect(switcher.chats.map(\.id) == [all[900].id])
    search.cancel()
    switcher.query = "Room 1"
    #expect(!switcher.chats.contains { $0.id == all[900].id })
    await stop(repository, task)
  }

  @Test func aSpaceBadgeCountsUnreadRoomsBeyondTheLoadedPage() async {
    let repository = FakeRoomListRepository()
    let space = RoomSummary(
      id: "!space:example.org", name: "Team", lastMessageText: nil, lastMessageSender: nil,
      lastActivity: nil, isSpace: true, spaceDescendantIds: [all[0].id, all[900].id])
    repository.known = [room(0, unread: 2), room(900, unread: 3)]
    let viewModel = ChatListViewModel(repository: repository, logOut: { true })
    let task = Task { await viewModel.start() }
    await waitUntil { repository.isStarted }
    repository.send([space, room(0, unread: 2)] + all[1..<RoomListPage.size])
    await waitUntil { viewModel.followsOlderUnread }
    #expect(viewModel.spaceUnread(of: space)?.unread == 2)
    let follow = Task { await viewModel.followOlderUnread() }
    await waitUntil { viewModel.spaceUnread(of: space)?.unread == 5 }
    #expect(!viewModel.visibleRooms.contains { $0.id == all[900].id })
    follow.cancel()
    await stop(repository, task)
  }

  @Test func theUnreadFilterShowsUnreadRoomsBeyondTheLoadedPage() async {
    let (viewModel, repository, task) = await started()
    repository.known = [room(900, unread: 1)]
    viewModel.filter = .unread
    #expect(viewModel.followsOlderUnread)
    let follow = Task { await viewModel.followOlderUnread() }
    await waitUntil { !viewModel.otherRooms.isEmpty }
    #expect(viewModel.otherRooms.map(\.id) == [all[900].id])
    viewModel.filter = .all
    #expect(viewModel.otherRooms.count == RoomListPage.size)
    #expect(repository.scopes == [.unread])
    follow.cancel()
    await stop(repository, task)
  }

  @Test func favouritesBeyondTheLoadedPageShowInTheFilterAndInAll() async {
    let (viewModel, repository, task) = await started()
    let favourite = RoomSummary(
      id: all[900].id, name: "Old Harbour", lastMessageText: nil, lastMessageSender: nil,
      lastActivity: nil, isFavourite: true)
    repository.known = [favourite]
    viewModel.filter = .favourites
    let follow = Task { await viewModel.followOlderFavourites() }
    await waitUntil { !viewModel.favouriteRooms.isEmpty }
    #expect(viewModel.favouriteRooms == [favourite])
    viewModel.filter = .all
    #expect(viewModel.favouriteRooms == [favourite])
    follow.cancel()
    await stop(repository, task)
  }

  @Test func markAllAsReadCoversUnreadRoomsBeyondTheLoadedPageOnce() async {
    let (viewModel, repository, task) = await started()
    repository.known = [room(0, unread: 1), room(900, unread: 1)]
    repository.send([room(0, unread: 1)] + all[1..<RoomListPage.size])
    await waitUntil { viewModel.unreadRooms.count == 1 }
    let follow = Task { await viewModel.followOlderUnread() }
    await waitUntil { viewModel.unreadRooms.count > 1 }
    #expect(viewModel.unreadRooms.map(\.id) == [all[0].id, all[900].id])
    follow.cancel()
    await stop(repository, task)
  }

  @Test func activityCountsTheSameInEveryFilterAndSearch() async {
    let (viewModel, repository, task) = await started()
    let mention = RoomSummary(
      id: all[900].id, name: "Old Harbour", lastMessageText: nil, lastMessageSender: nil,
      lastActivity: nil, unreadCount: 2, mentionCount: 2)
    repository.known = [mention]
    let follow = Task { await viewModel.followOlderUnread() }
    await waitUntil { viewModel.hasActivity }
    for filter in ChatListViewModel.Filter.allCases {
      viewModel.filter = filter
      #expect(viewModel.inbox.map(\.id) == [mention.id])
      #expect(viewModel.mentionTotal == 2)
    }
    viewModel.query = "nothing matches this"
    #expect(viewModel.inbox.map(\.id) == [mention.id])
    #expect(viewModel.mentionTotal == 2)
    follow.cancel()
    await stop(repository, task)
  }

  @Test func aLateResultDoesNotMoveTheQuickSwitcherHighlight() async {
    let (viewModel, repository, task) = await started()
    let switcher = QuickSwitcherViewModel(list: viewModel) { _ in }
    switcher.query = "Room 19"
    switcher.move(by: 2)
    let shown = switcher.current?.id
    let search = Task { await switcher.searchOlderRooms(clock: elapsed()) }
    await waitUntil { !repository.nameQueries.isEmpty }
    repository.publish([room(900, name: "Room 19 archive", unread: 1)], forQuery: "Room 19")
    await waitUntil { switcher.chats.contains { $0.id == all[900].id } }
    #expect(switcher.current?.id == shown)
    search.cancel()
    await stop(repository, task)
  }

  @Test func aLeftRoomGivesUpAfterAShortWait() async {
    let (viewModel, repository, task) = await started(loaded: 5)
    repository.stays = ["!left:example.org": .gone]
    let clock = ManualClock()
    let waiting = Task { await viewModel.summary(for: "!left:example.org", clock: clock) }
    await waitUntil { clock.sleeps != 0 }
    #expect(clock.waits == [.seconds(2)])
    clock.timeOut()
    #expect(await waiting.value == nil)
    await stop(repository, task)
  }

  @Test func aRoomRejoinedElsewhereOpensOnceSyncBringsIt() async {
    let (viewModel, repository, task) = await started(loaded: 5)
    repository.stays = [all[7].id: .gone]
    repository.known = []
    let waiting = Task { await viewModel.summary(for: all[7].id, clock: ManualClock()) }
    await waitUntil { !repository.summaryRequests.isEmpty }
    repository.send(Array(all.prefix(8)))
    #expect(await waiting.value == all[7])
    await stop(repository, task)
  }

  @Test func openingAnUnloadedRoomResolvesAtOnce() async {
    let (viewModel, repository, task) = await started()
    let found = await viewModel.summary(for: all[900].id, clock: ManualClock())
    #expect(found == all[900])
    await stop(repository, task)
  }

  @Test func aColdStartResolvesAsSoonAsTheListHasTheRoom() async {
    let repository = FakeRoomListRepository()
    let viewModel = ChatListViewModel(repository: repository, logOut: { true })
    let task = Task { await viewModel.start() }
    await waitUntil { repository.isStarted }
    let waiting = Task { await viewModel.summary(for: all[3].id, clock: ManualClock()) }
    await waitUntil { !repository.summaryRequests.isEmpty }
    repository.send(Array(all.prefix(5)))
    #expect(await waiting.value == all[3])
    await stop(repository, task)
  }

  @Test func anUnknownRoomGivesUpWhenTheTimeIsUp() async {
    let (viewModel, repository, task) = await started(loaded: 5)
    let clock = ManualClock()
    let waiting = Task { await viewModel.summary(for: "!gone:example.org", clock: clock) }
    clock.timeOut()
    #expect(await waiting.value == nil)
    await stop(repository, task)
  }

  @Test func anOldSpaceIsFoundByNameAndListsItsOldRooms() async {
    let (viewModel, repository, task) = await started(spaces: OldRoomSpaces())
    viewModel.query = "old team"
    let search = Task { await viewModel.searchOlderRooms(clock: elapsed()) }
    await waitUntil { !viewModel.visibleRooms.isEmpty }
    guard let found = viewModel.visibleRooms.first,
      let space = viewModel.makeSpace(found, onOpen: { _ in })
    else {
      Issue.record("no space")
      return
    }
    await space.load()
    #expect(space.children?.map(\.name) == ["Old Harbour"])
    search.cancel()
    await stop(repository, task)
  }

  @Test func typingWaitsForAPauseBeforeAskingTheList() async {
    let (viewModel, repository, task) = await started()
    let clock = ManualClock()
    viewModel.query = "harbour"
    let typedOver = Task { await viewModel.searchOlderRooms(clock: clock) }
    await waitUntil { clock.sleeps != 0 }
    #expect(repository.nameQueries.isEmpty)
    typedOver.cancel()
    await typedOver.value
    #expect(repository.nameQueries.isEmpty)
    let pause = ManualClock()
    let paused = Task { await viewModel.searchOlderRooms(clock: pause) }
    await waitUntil { pause.sleeps != 0 }
    pause.timeOut()
    await waitUntil { !viewModel.visibleRooms.isEmpty }
    #expect(repository.nameQueries == ["harbour"])
    paused.cancel()
    await stop(repository, task)
  }

  @Test func messageResultsOfOldRoomsKeepTheirNamesWhileTypingOn() async {
    let (viewModel, repository, task) = await started(search: OldRoomMessages())
    viewModel.query = "hel"
    await viewModel.searchMessages(clock: elapsed())
    let result = viewModel.messageResults.first
    #expect(result.flatMap(viewModel.room(of:))?.name == "Old Harbour")
    viewModel.query = "hell"
    #expect(result.flatMap(viewModel.room(of:))?.name == "Old Harbour")
    await stop(repository, task)
  }
}

private struct OldRoomMessages: RoomSearchRepository {
  func search(_ term: String, roomId: String, from nextBatch: String?)
    async throws(RoomSearchError) -> RoomSearchPage
  {
    RoomSearchPage(results: [], nextBatch: nil)
  }

  func searchEverywhere(_ term: String, from nextBatch: String?)
    async throws(RoomSearchError) -> RoomSearchPage
  {
    RoomSearchPage(
      results: [
        RoomSearchResult(
          eventId: "$1", senderId: "@a:example.org", senderName: "A",
          date: Date(timeIntervalSince1970: 1), text: "hello", roomId: "!900:example.org")
      ], nextBatch: nil)
  }
}

private struct OldRoomSpaces: SpacesRepository {
  func children(of spaceId: String) async throws(SpacesError) -> [SpaceChild] {
    [
      SpaceChild(
        id: "!900:example.org", name: "Old Harbour", topic: nil, avatar: nil, memberCount: 2,
        isJoined: true, isSpace: false, via: [], isBroadcast: false)
    ]
  }

  func join(_ child: SpaceChild) async throws(SpacesError) -> String { child.id }
}
