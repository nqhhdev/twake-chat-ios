import ChatListTestSupport
import Domain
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

  init() { (fired, fire) = AsyncStream<Void>.makeStream() }

  var now: Instant { Instant(offset: .zero) }
  var minimumResolution: Duration { .zero }

  func timeOut() { fire.yield() }

  func sleep(until deadline: Instant, tolerance: Duration?) async throws {
    for await _ in fired { return }
    throw CancellationError()
  }
}

private func room(_ index: Int, name: String? = nil, unread: Int = 0) -> RoomSummary {
  RoomSummary(
    id: "!\(index):example.org", name: name ?? "Room \(index)", lastMessageText: nil,
    lastMessageSender: nil, lastActivity: Date(timeIntervalSince1970: Double(10_000 - index)),
    unreadCount: unread)
}

@MainActor
struct OlderRoomsTests {
  private let all = (0..<1000).map { room($0, name: $0 == 900 ? "Old Harbour" : nil) }

  private func started(
    loaded: Int = RoomListPage.size, search: (any RoomSearchRepository)? = nil
  ) async -> (ChatListViewModel, FakeRoomListRepository, Task<Void, Never>) {
    let repository = FakeRoomListRepository()
    repository.known = all
    let viewModel = ChatListViewModel(
      repository: repository, messageSearch: search, logOut: { true })
    let task = Task { await viewModel.start() }
    while !repository.isStarted { await Task.yield() }
    repository.send(Array(all.prefix(loaded)))
    while viewModel.loadedRooms.count != loaded { await Task.yield() }
    return (viewModel, repository, task)
  }

  private func stop(_ repository: FakeRoomListRepository, _ task: Task<Void, Never>) async {
    repository.finish()
    await task.value
  }

  @Test func nameSearchFindsARoomBeyondTheLoadedPage() async {
    let (viewModel, repository, task) = await started()
    viewModel.query = "harbour"
    let search = Task { await viewModel.searchOlderRooms() }
    while viewModel.visibleRooms.isEmpty { await Task.yield() }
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
    let search = Task { await viewModel.searchOlderRooms() }
    while viewModel.visibleRooms.isEmpty { await Task.yield() }
    viewModel.query = "Room 95"
    repository.publish([all[900]], forQuery: "harbour")
    await search.value
    #expect(!viewModel.visibleRooms.contains { $0.id == all[900].id })
    await stop(repository, task)
  }

  @Test func anAccountWithFewRoomsAsksForNothingMore() async {
    let (viewModel, repository, task) = await started(loaded: 10)
    viewModel.query = "harbour"
    await viewModel.searchOlderRooms()
    viewModel.selectFolder(Folder(name: "Work"))
    #expect(repository.nameQueries.isEmpty)
    #expect(repository.loadMoreCount == 0)
    await stop(repository, task)
  }

  @Test func aSelectedFolderPagesUntilTheListStopsGrowing() async {
    let (viewModel, repository, task) = await started()
    viewModel.folderState = FolderState(saved: [Folder(name: "Work")])
    viewModel.selectFolder(Folder(name: "Work"))
    while repository.loadMoreCount < 1 { await Task.yield() }
    repository.send(Array(all.prefix(400)))
    while repository.loadMoreCount < 2 { await Task.yield() }
    repository.send(Array(all.prefix(400)))
    #expect(repository.loadMoreCount == 2)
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
    while !repository.isStarted { await Task.yield() }
    let waiting = Task { await viewModel.summary(for: all[3].id, clock: ManualClock()) }
    while repository.summaryRequests.isEmpty { await Task.yield() }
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

  @Test func aSpaceListsAndOpensItsOldRooms() async {
    let (viewModel, repository, task) = await started()
    let space = RoomSummary(
      id: "!space:example.org", name: "Team", lastMessageText: nil, lastMessageSender: nil,
      lastActivity: nil, isSpace: true)
    var opened: RoomSummary?
    let spaces = SpaceViewModel(
      space: space, repository: OldRoomSpaces(), picture: { _ in nil }, onOpen: { opened = $0 })
    await spaces.load()
    guard let child = spaces.children?.first else {
      Issue.record("no child")
      return
    }
    await spaces.open(child)
    #expect(opened?.id == all[900].id)
    #expect(opened?.name == "Old Harbour")
    #expect(!viewModel.loadedRooms.contains { $0.id == all[900].id })
    await stop(repository, task)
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
