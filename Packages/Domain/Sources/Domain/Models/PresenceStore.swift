import Foundation

public enum PresenceReading: Sendable, Equatable {
  case presence(Presence)
  case disabled
  case unavailable

  public static func parse(status: Int, body: Data) -> PresenceReading {
    if status == 403 || status == 404 { return .disabled }
    guard status == 200,
      let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
    else { return .unavailable }
    if object["errcode"] as? String == "M_FORBIDDEN" { return .disabled }
    return .presence(.from(object))
  }
}

public actor PresenceStore {
  public static let standardFreshness: Duration = .seconds(60)
  public static let openDirectFreshness: Duration = .seconds(15)
  public static let visibleSettle: Duration = .milliseconds(300)
  public static let maxConcurrentRequests = 4
  public static let offlineAnswersBeforeStop = 5

  private struct Cached: Sendable {
    let presence: Presence
    let at: ContinuousClock.Instant
  }

  private let read: @Sendable (String) async -> PresenceReading
  private let isActive: @Sendable () -> Bool
  private let isPaused: @Sendable () async -> Bool
  private var cache: [String: Cached] = [:]
  private var inFlight: [String: Task<Presence?, Never>] = [:]
  private var running = 0
  private var waiting: [CheckedContinuation<Void, Never>] = []
  private var offlineStreak = 0
  private var stopped = false

  public init(
    read: @escaping @Sendable (String) async -> PresenceReading,
    isActive: @escaping @Sendable () -> Bool = { true },
    isPaused: @escaping @Sendable () async -> Bool = { false }
  ) {
    self.read = read
    self.isActive = isActive
    self.isPaused = isPaused
  }

  public func presence(
    of userId: String, freshness: Duration = PresenceStore.standardFreshness,
    now: ContinuousClock.Instant = .now
  ) async -> Presence? {
    if await isPaused() { return nil }
    if stopped { return nil }
    if !isActive() { return cache[userId]?.presence }
    if let cached = cache[userId], now >= cached.at, now - cached.at < freshness {
      return cached.presence
    }
    if let pending = inFlight[userId] { return await pending.value }
    let pending = Task<Presence?, Never> { await self.load(userId, at: now) }
    inFlight[userId] = pending
    return await pending.value
  }

  public func trimMemory() {
    cache = [:]
  }

  private func load(_ userId: String, at: ContinuousClock.Instant) async -> Presence? {
    await acquire()
    defer { release() }
    if await isPaused() {
      inFlight[userId] = nil
      return nil
    }
    if stopped || !isActive() {
      inFlight[userId] = nil
      return stopped ? nil : cache[userId]?.presence
    }
    let reading = await read(userId)
    let paused = await isPaused()
    if stopped {
      inFlight[userId] = nil
      return nil
    }
    if paused, reading != .disabled {
      inFlight[userId] = nil
      return nil
    }
    switch reading {
    case .disabled:
      stop()
      return nil
    case .unavailable:
      inFlight[userId] = nil
      return cache[userId]?.presence
    case .presence(let presence):
      if note(presence) {
        stop()
        return nil
      }
      cache[userId] = Cached(presence: presence, at: at)
      inFlight[userId] = nil
      return presence
    }
  }

  private func note(_ presence: Presence) -> Bool {
    if !presence.isOnline, !presence.isAway, presence.lastActive == nil {
      offlineStreak += 1
      return offlineStreak >= Self.offlineAnswersBeforeStop
    }
    offlineStreak = 0
    return false
  }

  private func stop() {
    stopped = true
    cache.removeAll()
    inFlight.removeAll()
  }

  private func acquire() async {
    if running < Self.maxConcurrentRequests {
      running += 1
      return
    }
    await withCheckedContinuation { waiting.append($0) }
  }

  private func release() {
    running -= 1
    guard !waiting.isEmpty else { return }
    running += 1
    waiting.removeFirst().resume()
  }
}
