import ChatListTestSupport
import Domain
import DomainTestSupport
import Foundation
import Testing

@testable import ChatList

final class ActivityClock: Clock, @unchecked Sendable {
  struct Instant: InstantProtocol {
    var offset: Duration = .zero
    func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
    func duration(to other: Instant) -> Duration { other.offset - offset }
    static func < (left: Instant, right: Instant) -> Bool { left.offset < right.offset }
  }

  private(set) var now = Instant()
  let minimumResolution = Duration.zero

  func advance(by duration: Duration) { now = now.advanced(by: duration) }
  func sleep(until deadline: Instant, tolerance: Duration?) async throws {}
}

actor Gate {
  private var isOpen = true
  private var held: [CheckedContinuation<Void, Never>] = []

  func close() { isOpen = false }

  func pass() async {
    guard !isOpen else { return }
    await withCheckedContinuation { held.append($0) }
  }

  func waitForArrival(sourceLocation: SourceLocation = #_sourceLocation) async {
    await waitUntil(sourceLocation: sourceLocation) { !held.isEmpty }
  }

  func open() {
    isOpen = true
    for continuation in held { continuation.resume() }
    held = []
  }
}

final class FakeActivityReactions: ActivityReactionsRepository, @unchecked Sendable {
  private(set) var calls: [[String]] = []
  private(set) var cancelledCalls = 0
  var keys: [String: [String]] = [:]
  var failing: Set<String> = []
  let gate = Gate()

  var openedTimelines: Int { calls.reduce(0) { $0 + $1.count } }

  func reactions(inRooms roomIds: [String]) async -> [String: [ActivityReaction]] {
    calls.append(roomIds)
    await gate.pass()
    if Task.isCancelled {
      cancelledCalls += 1
      return [:]
    }
    var found: [String: [ActivityReaction]] = [:]
    for roomId in roomIds where !failing.contains(roomId) {
      found[roomId] = (keys[roomId] ?? []).map { Self.reaction(roomId, $0) }
    }
    return found
  }

  static func reaction(_ roomId: String, _ key: String) -> ActivityReaction {
    ActivityReaction(
      roomId: roomId, roomName: roomId, eventId: "$1", key: key, senderId: "@a:x",
      senderName: "Alice", reactedAt: Date(timeIntervalSince1970: 1), messageText: "Lunch?")
  }
}

final class FakeActivityThreads: ThreadPrefsRepository, @unchecked Sendable {
  private(set) var calls: [[String]] = []
  var followed: [FollowedThread] = []
  var prefs: [ThreadPrefEntry] = []
  var active: [String: [FollowedThread]] = [:]
  var failing: Set<String> = []

  func threadPrefs() async -> [ThreadPrefEntry] { prefs }
  func setThreadPref(_ pref: ThreadPref, roomId: String, threadId: String)
    async throws(TimelineError)
  {}
  func followedThreads() async -> [FollowedThread] { followed }
  func activeThreads(inRooms roomIds: [String]) async -> [String: [FollowedThread]] {
    calls.append(roomIds)
    var found: [String: [FollowedThread]] = [:]
    for roomId in roomIds where !failing.contains(roomId) {
      found[roomId] = active[roomId] ?? []
    }
    return found
  }

  static func thread(_ roomId: String, _ threadId: String) -> FollowedThread {
    FollowedThread(
      entry: ThreadPrefEntry(roomId: roomId, threadId: threadId, pref: .follow),
      roomName: roomId, rootSenderName: nil, rootText: nil, date: nil)
  }
}

@MainActor
final class ActivityHarness {
  let repository = FakeRoomListRepository()
  let reactions = FakeActivityReactions()
  let threads = FakeActivityThreads()
  let clock = ActivityClock()
  private(set) lazy var viewModel = ChatListViewModel(
    repository: repository, threadPrefs: threads, activityReactions: reactions,
    activityClock: clock, logOut: { true })
  private var running: Task<Void, Never>?

  func start(_ rooms: [RoomSummary], sourceLocation: SourceLocation = #_sourceLocation) async {
    running = Task { [viewModel] in await viewModel.start() }
    await waitUntil(sourceLocation: sourceLocation) { repository.isStarted }
    await send(rooms, sourceLocation: sourceLocation)
  }

  func send(_ rooms: [RoomSummary], sourceLocation: SourceLocation = #_sourceLocation) async {
    repository.send(rooms)
    let expected: ChatListViewModel.State = rooms.isEmpty ? .empty : .loaded(rooms)
    await waitUntil(sourceLocation: sourceLocation) { viewModel.state == expected }
  }

  func open() async {
    await viewModel.activityAppeared(ActivityVisit())
  }

  func stop() {
    running?.cancel()
    repository.finish()
  }

  static func room(
    _ id: String, at seconds: TimeInterval = 1, muted: Bool = false, mentions: Int = 0
  ) -> RoomSummary {
    RoomSummary(
      id: id, name: id, lastMessageText: nil, lastMessageSender: nil,
      lastActivity: Date(timeIntervalSince1970: seconds), mentionCount: mentions, isMuted: muted)
  }
}
