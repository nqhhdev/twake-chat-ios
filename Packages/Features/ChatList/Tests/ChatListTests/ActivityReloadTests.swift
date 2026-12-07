import ChatListTestSupport
import Domain
import Foundation
import Testing

@testable import ChatList

private final class CountingReactions: ActivityReactionsRepository, @unchecked Sendable {
  private(set) var calls: [[String]] = []

  func reactions(inRooms roomIds: [String]) async -> [ActivityReaction] {
    calls.append(roomIds)
    return []
  }
}

private final class CountingThreads: ThreadPrefsRepository, @unchecked Sendable {
  private(set) var calls: [[String]] = []

  func threadPrefs() async -> [ThreadPrefEntry] { [] }
  func setThreadPref(_ pref: ThreadPref, roomId: String, threadId: String)
    async throws(TimelineError)
  {}
  func followedThreads() async -> [FollowedThread] { [] }
  func activeThreads(inRooms roomIds: [String]) async -> [FollowedThread] {
    calls.append(roomIds)
    return []
  }
}

@MainActor
struct ActivityReloadTests {
  private func room(_ id: String, at seconds: TimeInterval) -> RoomSummary {
    RoomSummary(
      id: id, name: id, lastMessageText: nil, lastMessageSender: nil,
      lastActivity: Date(timeIntervalSince1970: seconds))
  }

  private func waitUntil(_ condition: () -> Bool) async {
    for _ in 0..<10_000 where !condition() { await Task.yield() }
  }

  private func viewModel(
    _ repository: FakeRoomListRepository, _ reactions: CountingReactions,
    _ threads: CountingThreads
  ) -> ChatListViewModel {
    ChatListViewModel(
      repository: repository, threadPrefs: threads, activityReactions: reactions, logOut: { true })
  }

  @Test func appearLoadsOnceAndPullToRefreshLoadsAgain() async {
    let repository = FakeRoomListRepository()
    let reactions = CountingReactions()
    let threads = CountingThreads()
    let viewModel = viewModel(repository, reactions, threads)
    let task = Task { await viewModel.start() }
    await waitUntil { repository.isStarted }
    repository.send([room("!a:example.org", at: 1), room("!b:example.org", at: 2)])
    await waitUntil { viewModel.joinedRooms.count == 2 }

    await viewModel.activityAppeared()
    await viewModel.activityAppeared()

    #expect(reactions.calls.count == 1)
    #expect(threads.calls.count == 1)

    await viewModel.refreshActivity()

    #expect(reactions.calls.count == 2)
    #expect(threads.calls.count == 2)
    #expect(reactions.calls[1] == ["!a:example.org", "!b:example.org"])
    task.cancel()
    repository.finish()
  }

  @Test func secondLoadAsksOnlyForRoomsWhoseSummaryChanged() async {
    let repository = FakeRoomListRepository()
    let reactions = CountingReactions()
    let threads = CountingThreads()
    let viewModel = viewModel(repository, reactions, threads)
    let unchanged = room("!a:example.org", at: 1)
    let task = Task { await viewModel.start() }
    await waitUntil { repository.isStarted }
    repository.send([unchanged, room("!b:example.org", at: 2)])
    await waitUntil { viewModel.joinedRooms.count == 2 }
    await viewModel.activityAppeared()

    repository.send([unchanged, room("!b:example.org", at: 9)])
    await waitUntil { reactions.calls.count >= 2 }

    #expect(reactions.calls.last == ["!b:example.org"])
    #expect(threads.calls.last == ["!b:example.org"])
    task.cancel()
    repository.finish()
  }
}
