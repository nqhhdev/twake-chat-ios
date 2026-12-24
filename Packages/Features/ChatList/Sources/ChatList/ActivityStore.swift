import Domain
import Foundation
import Observation

@MainActor @Observable
final class ActivityStore {
  static let reactionRoomLimit = 20
  static let threadRoomLimit = 10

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
    private var stamps: [String: Stamp] = [:]

    func outdated(in rooms: [RoomSummary], full: Bool) -> [RoomSummary] {
      full ? rooms : rooms.filter { stamps[$0.id] != Stamp($0) }
    }

    mutating func keep(only rooms: [RoomSummary]) {
      let kept = Set(rooms.map(\.id))
      values = values.filter { kept.contains($0.key) }
      stamps = stamps.filter { kept.contains($0.key) }
    }

    mutating func save(_ found: [String: [Value]], for rooms: [RoomSummary]) {
      for room in rooms {
        if let value = found[room.id] {
          values[room.id] = value
          stamps[room.id] = Stamp(room)
        } else {
          stamps[room.id] = nil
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

  init(
    reactions: (any ActivityReactionsRepository)?, threads: (any ThreadPrefsRepository)?
  ) {
    reactionRepository = reactions
    threadRepository = threads
  }

  static func eligible(_ rooms: [RoomSummary]) -> [RoomSummary] {
    rooms.filter { !$0.isSpace && !$0.isMuted && !$0.isArchived }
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

  func load(full: Bool, rooms: @escaping @MainActor () -> [RoomSummary]?) async -> Bool {
    let previous = lastLoad
    let asked = generation
    let task = Task { [weak self] () -> Bool in
      _ = await previous?.value
      guard let self, !Task.isCancelled, asked == generation, let rooms = rooms() else {
        return false
      }
      let eligible = Self.eligible(rooms)
      async let reactions: Void = loadReactions(eligible, full: full, generation: asked)
      async let threads: Void = loadThreads(eligible, full: full, generation: asked)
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

  private func loadReactions(_ eligible: [RoomSummary], full: Bool, generation asked: Int) async {
    guard let reactionRepository else { return }
    let window = Array(eligible.prefix(Self.reactionRoomLimit))
    reactionCache.keep(only: window)
    let outdated = reactionCache.outdated(in: window, full: full)
    guard !outdated.isEmpty else { return }
    let found = await reactionRepository.reactions(inRooms: outdated.map(\.id))
    guard asked == generation else { return }
    reactionCache.save(found, for: outdated)
  }

  private func loadThreads(_ eligible: [RoomSummary], full: Bool, generation asked: Int) async {
    guard let threadRepository else { return }
    let window = Array(eligible.prefix(Self.threadRoomLimit))
    activeCache.keep(only: window)
    let outdated = activeCache.outdated(in: window, full: full)
    async let byChoice = threadRepository.followedThreads()
    async let choices = threadRepository.threadPrefs()
    let found =
      outdated.isEmpty
      ? [:] : await threadRepository.activeThreads(inRooms: outdated.map(\.id))
    let (newFollowed, newPrefs) = await (byChoice, choices)
    guard asked == generation else { return }
    activeCache.save(found, for: outdated)
    guard !Task.isCancelled else { return }
    followed = newFollowed
    prefs = newPrefs
    roomsWhenFollowedLoaded = Set(eligible.map(\.id))
  }
}

@MainActor
final class ActivityVisit {
  var isLoaded = false
  private var refresh: Task<Void, Never>?

  func pull(_ work: @escaping @MainActor () async -> Void) async {
    let task = Task { await work() }
    refresh = task
    await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
  }

  func leave() {
    refresh?.cancel()
  }
}
