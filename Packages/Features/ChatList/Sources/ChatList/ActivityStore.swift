import Domain
import Foundation
import Observation

@MainActor @Observable
final class ActivityStore {
  static let reactionRoomLimit = 20
  static let threadRoomLimit = 10
  nonisolated static let maxAge = Duration.seconds(120)

  struct Window: Equatable {
    var reactions: Set<String> = []
    var threads: Set<String> = []

    var isEmpty: Bool { reactions.isEmpty && threads.isEmpty }

    func subtracting(_ other: Window) -> Window {
      Window(
        reactions: reactions.subtracting(other.reactions),
        threads: threads.subtracting(other.threads))
    }
  }

  enum Reading {
    case outdated
    case everything
    case only(Window, followed: Bool)
  }

  private struct Stamp: Equatable {
    var name: String
    var lastActivity: Date?
    var unreadCount: Int
    var mentionCount: Int
    var lastMessageKind: RoomSummary.MessageKind?
    var lastMessageText: String?

    init(_ room: RoomSummary) {
      name = room.name
      lastActivity = room.lastActivity
      unreadCount = room.unreadCount
      mentionCount = room.mentionCount
      lastMessageKind = room.lastMessageKind
      lastMessageText = room.lastMessageText
    }
  }

  private struct Cache<Value> {
    private(set) var values: [String: [Value]] = [:]
    private var reads: [String: (stamp: Stamp, at: Duration)] = [:]

    func outdated(in rooms: [RoomSummary], at now: Duration) -> [RoomSummary] {
      rooms.filter { room in
        guard let read = reads[room.id] else { return true }
        return read.stamp != Stamp(room) || now - read.at >= ActivityStore.maxAge
      }
    }

    mutating func keep(only rooms: [RoomSummary]) {
      let kept = Set(rooms.map(\.id))
      values = values.filter { kept.contains($0.key) }
      reads = reads.filter { kept.contains($0.key) }
    }

    mutating func save(_ found: [String: [Value]], for rooms: [RoomSummary], at now: Duration) {
      for room in rooms {
        if let value = found[room.id] {
          values[room.id] = value
          reads[room.id] = (Stamp(room), now)
        } else {
          reads[room.id] = nil
        }
      }
    }
  }

  private var reactionCache = Cache<ActivityReaction>()
  private var activeCache = Cache<FollowedThread>()
  private var followed: [FollowedThread] = []
  private var prefs: [ThreadPrefEntry] = []
  private var roomsWhenFollowedLoaded: Set<String> = []
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var lastLoad: Task<Bool, Never>?
  @ObservationIgnored private let reactionRepository: (any ActivityReactionsRepository)?
  @ObservationIgnored private let threadRepository: (any ThreadPrefsRepository)?

  @ObservationIgnored private let now: () -> Duration

  init(
    reactions: (any ActivityReactionsRepository)?, threads: (any ThreadPrefsRepository)?,
    clock: any Clock<Duration>
  ) {
    now = Self.stopwatch(clock)
    reactionRepository = reactions
    threadRepository = threads
  }

  private static func stopwatch<C: Clock<Duration>>(_ clock: C) -> () -> Duration {
    let start = clock.now
    return { start.duration(to: clock.now) }
  }

  static func eligible(_ rooms: [RoomSummary]) -> [RoomSummary] {
    rooms.filter { !$0.isSpace && !$0.isArchived }
  }

  static func window(_ rooms: [RoomSummary]) -> Window {
    let ids = eligible(rooms).map(\.id)
    return Window(
      reactions: Set(ids.prefix(reactionRoomLimit)), threads: Set(ids.prefix(threadRoomLimit)))
  }

  func reactions(in rooms: [RoomSummary]?) -> [ActivityReaction] {
    let shown =
      rooms.map { Self.eligible($0).prefix(Self.reactionRoomLimit).map(\.id) }
      ?? Array(reactionCache.values.keys)
    return ActivityReactions.newest(
      shown.flatMap { reactionCache.values[$0] ?? [] }, ownUserId: nil)
  }

  func followedThreads(in rooms: [RoomSummary]?) -> [FollowedThread] {
    let eligible = rooms.map(Self.eligible)
    let activeRooms =
      eligible.map { $0.prefix(Self.threadRoomLimit).map(\.id) }
      ?? Array(activeCache.values.keys)
    let silenced = Set(
      prefs.filter { $0.pref != .follow }.map { "\($0.roomId)|\($0.threadId)" })
    let active = activeRooms.flatMap { activeCache.values[$0] ?? [] }
      .filter { !silenced.contains("\($0.entry.roomId)|\($0.entry.threadId)") }
    var hidden = Set<String>()
    if let rooms, let eligible {
      hidden = roomsWhenFollowedLoaded.union(rooms.map(\.id)).subtracting(eligible.map(\.id))
    }
    return FollowedThread.merged(followed: followed, active: active)
      .filter { !hidden.contains($0.entry.roomId) }
  }

  func load(_ reading: Reading, rooms: @escaping @MainActor () -> [RoomSummary]?) async -> Bool {
    let previous = lastLoad
    let asked = generation
    let task = Task { [weak self] () -> Bool in
      _ = await previous?.value
      guard let self, !Task.isCancelled, asked == generation else { return false }
      guard let rooms = rooms() else {
        if case .only(_, followed: true) = reading {
          await loadFollowed(generation: asked)
        }
        return false
      }
      let eligible = Self.eligible(rooms)
      async let reactions: Void = loadReactions(eligible, reading, generation: asked)
      async let threads: Void = loadThreads(eligible, reading, generation: asked)
      _ = await (reactions, threads)
      return !Task.isCancelled && asked == generation
    }
    lastLoad = task
    return await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
  }

  func clear() {
    generation += 1
    lastLoad?.cancel()
    reactionCache = Cache()
    activeCache = Cache()
    followed = []
    prefs = []
    roomsWhenFollowedLoaded = []
  }

  private func loadReactions(_ eligible: [RoomSummary], _ reading: Reading, generation asked: Int)
    async
  {
    guard let reactionRepository else { return }
    let window = Array(eligible.prefix(Self.reactionRoomLimit))
    let time = now()
    let wanted: [RoomSummary]
    switch reading {
    case .outdated:
      reactionCache.keep(only: window)
      wanted = reactionCache.outdated(in: window, at: time)
    case .everything:
      reactionCache.keep(only: window)
      wanted = window
    case .only(let entering, _):
      wanted = reactionCache.outdated(
        in: window.filter { entering.reactions.contains($0.id) }, at: time)
    }
    guard !wanted.isEmpty else { return }
    let found = await reactionRepository.reactions(inRooms: wanted.map(\.id))
    guard asked == generation else { return }
    reactionCache.save(found, for: wanted, at: time)
  }

  private func loadThreads(_ eligible: [RoomSummary], _ reading: Reading, generation asked: Int)
    async
  {
    guard let threadRepository else { return }
    let window = Array(eligible.prefix(Self.threadRoomLimit))
    let time = now()
    let wanted: [RoomSummary]
    var asksFollowed = true
    switch reading {
    case .outdated:
      activeCache.keep(only: window)
      wanted = activeCache.outdated(in: window, at: time)
    case .everything:
      activeCache.keep(only: window)
      wanted = window
    case .only(let entering, let followed):
      wanted = activeCache.outdated(
        in: window.filter { entering.threads.contains($0.id) }, at: time)
      asksFollowed = followed
    }
    async let byChoice: Void =
      asksFollowed ? loadFollowed(generation: asked, roomIds: eligible.map(\.id)) : ()
    let found =
      wanted.isEmpty ? [:] : await threadRepository.activeThreads(inRooms: wanted.map(\.id))
    await byChoice
    guard asked == generation else { return }
    activeCache.save(found, for: wanted, at: time)
  }

  private func loadFollowed(generation asked: Int, roomIds: [String]? = nil) async {
    guard let threadRepository else { return }
    async let byChoice = threadRepository.followedThreads()
    async let choices = threadRepository.threadPrefs()
    let (newFollowed, newPrefs) = await (byChoice, choices)
    guard asked == generation, !Task.isCancelled else { return }
    followed = newFollowed
    prefs = newPrefs
    if let roomIds { roomsWhenFollowedLoaded = Set(roomIds) }
  }
}

@MainActor
final class ActivityVisit {
  var isLoaded = false
  var isVisible = false
  var seenRooms = ActivityStore.Window()
  var openedRooms: Set<String> = []
  private var tasks: [Task<Void, Never>] = []

  @discardableResult
  func start(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
    let task = Task { await work() }
    tasks.append(task)
    return task
  }

  func pull(_ work: @escaping @MainActor () async -> Void) async {
    let task = start(work)
    await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
  }

  func leave() {
    isVisible = false
    for task in tasks { task.cancel() }
    tasks = []
  }
}
