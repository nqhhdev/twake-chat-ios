import AppShared
import Foundation

struct RoomStateEvents: @unchecked Sendable {
  let events: [[String: Any]]
  var order = 0

  static let empty = RoomStateEvents(events: [])
}

struct RoomStateCommand: @unchecked Sendable {
  let bot: String
  let content: [String: Any]
}

struct RoomStatePack: @unchecked Sendable {
  let key: String
  let content: [String: Any]
}

enum RoomStateSnapshot {
  static let lifetime: TimeInterval = 600

  static func commandContents(in events: [[String: Any]]) -> [RoomStateCommand] {
    events.compactMap { event in
      guard let type = event["type"] as? String,
        type == "org.matrix.msc4332.commands" || type == "m.bot.commands",
        let bot = event["state_key"] as? String, !bot.isEmpty,
        let content = event["content"] as? [String: Any]
      else { return nil }
      return RoomStateCommand(bot: bot, content: content)
    }
  }

  static func roomPacks(in events: [[String: Any]]) -> [RoomStatePack] {
    events.compactMap { event in
      guard event["type"] as? String == ImagePackMapper.roomPackType,
        let key = event["state_key"] as? String,
        let content = event["content"] as? [String: Any]
      else { return nil }
      return RoomStatePack(key: key, content: content)
    }
  }

  static func isFullState(_ url: URL?) -> Bool {
    guard let url else { return false }
    let parts = url.path.split(separator: "/")
    guard parts.count == 6 else { return false }
    return parts[0] == "_matrix" && parts[1] == "client" && parts[3] == "rooms"
      && parts[5] == "state"
  }
}

actor RoomStateStore {
  static let shared = RoomStateStore()

  private struct Key: Hashable, Sendable {
    let accountId: String
    let roomId: String
  }

  private struct Entry {
    let events: RoomStateEvents
    let at: Date
  }

  private let session: URLSession
  private let now: @Sendable () -> Date
  private let ttl: TimeInterval
  private var cache: [Key: Entry] = [:]
  private var generation: [Key: Int] = [:]
  private var inflight: [Key: Task<RoomStateEvents?, Never>] = [:]
  private var loads = 0
  var waitingMarks: [String: [String: String]] = [:]
  var refreshingMeetings: Set<String> = []
  private let memoryWarnings: MemoryWarnings

  init(
    session: URLSession = .shared, now: @escaping @Sendable () -> Date = { Date() },
    ttl: TimeInterval = RoomStateSnapshot.lifetime, notifications: NotificationCenter = .default
  ) {
    self.session = session
    self.now = now
    self.ttl = ttl
    memoryWarnings = MemoryWarnings(notifications)
    memoryWarnings.follow { [weak self] in
      guard let self else { return }
      Task { await self.trimMemory() }
    }
  }

  func trimMemory() {
    cache = [:]
  }

  var cachedCount: Int { cache.count }

  func events(accountId: String, roomId: String, request: URLRequest) async -> RoomStateEvents {
    await read(accountId: accountId, roomId: roomId, request: request) ?? .empty
  }

  func cached(accountId: String, roomId: String) -> RoomStateEvents? {
    cache[Key(accountId: accountId, roomId: roomId)]?.events
  }

  func isReading(accountId: String, roomId: String) -> Bool {
    inflight[Key(accountId: accountId, roomId: roomId)] != nil
  }

  func read(accountId: String, roomId: String, request: URLRequest) async -> RoomStateEvents? {
    let key = Key(accountId: accountId, roomId: roomId)
    let first = await fetch(key, request: request)
    guard first.isOutdated else { return first.events }
    return await fetch(key, request: request).events
  }

  private func fetch(_ key: Key, request: URLRequest) async -> (
    events: RoomStateEvents?, isOutdated: Bool
  ) {
    if let entry = cache[key], now().timeIntervalSince(entry.at) < ttl {
      return (entry.events, false)
    }
    let token = generation[key, default: 0]
    let task: Task<RoomStateEvents?, Never>
    if let running = inflight[key] {
      task = running
    } else {
      let session = session
      var sent = request
      sent.cachePolicy = .reloadIgnoringLocalCacheData
      loads += 1
      let order = loads
      task = Task {
        var loaded = await Self.load(session: session, request: sent)
        loaded?.order = order
        return loaded
      }
      inflight[key] = task
    }
    let loaded = await task.value
    guard generation[key, default: 0] == token else { return (loaded, true) }
    inflight[key] = nil
    if let loaded {
      cache[key] = Entry(events: loaded, at: now())
    }
    return (loaded, false)
  }

  func invalidate(accountId: String, roomId: String) {
    let key = Key(accountId: accountId, roomId: roomId)
    cache[key] = nil
    inflight[key] = nil
    generation[key, default: 0] += 1
  }

  private static func load(session: URLSession, request: URLRequest) async -> RoomStateEvents? {
    guard let (data, response) = try? await session.data(for: request),
      (response as? HTTPURLResponse)?.statusCode == 200,
      let events = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
    else { return nil }
    return RoomStateEvents(events: events)
  }
}

struct ImagePackContent: @unchecked Sendable {
  let id: String
  let content: [String: Any]
  let fallbackName: String
}

actor ImagePackCache {
  static let shared = ImagePackCache()

  private struct Foreign {
    let accountData: String
    let packs: [ImagePackContent]
  }

  private var inflight: [String: Task<[ImagePackContent], Never>] = [:]
  private var foreign: [String: Foreign] = [:]
  private var foreignInflight: [String: Task<[ImagePackContent], Never>] = [:]
  private let memoryWarnings: MemoryWarnings

  init(notifications: NotificationCenter = .default) {
    memoryWarnings = MemoryWarnings(notifications)
    memoryWarnings.follow { [weak self] in
      guard let self else { return }
      Task { await self.trimMemory() }
    }
  }

  func trimMemory() {
    foreign = [:]
  }

  var cachedForeignCount: Int { foreign.count }

  func roomPacks(
    accountId: String, roomId: String,
    load: @escaping @Sendable () async -> [ImagePackContent]
  ) async -> [ImagePackContent] {
    let key = accountId + "\u{1e}" + roomId
    if let task = inflight[key] {
      return await task.value
    }
    let task = Task { await load() }
    inflight[key] = task
    let packs = await task.value
    inflight[key] = nil
    return packs
  }

  func foreignPacks(
    accountId: String, accountData: String,
    load: @escaping @Sendable () async -> [ImagePackContent]
  ) async -> [ImagePackContent] {
    if let cached = foreign[accountId], cached.accountData == accountData {
      return cached.packs
    }
    let key = accountId + "\u{1e}" + accountData
    if let task = foreignInflight[key] {
      return await task.value
    }
    let task = Task { await load() }
    foreignInflight[key] = task
    let packs = await task.value
    foreignInflight[key] = nil
    foreign[accountId] = Foreign(accountData: accountData, packs: packs)
    return packs
  }
}
