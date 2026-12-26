import Foundation

public enum MeetingRead: Sendable, Equatable {
  case card(MeetingCard)
  case unavailable
  case undecrypted
  case failed

  public var card: MeetingCard? {
    if case .card(let card) = self { card } else { nil }
  }
}

public actor MeetingCards {
  public static let resolveLimit = 4

  private struct Key: Hashable {
    let roomId: String
    let eventId: String
  }

  private var cards: [Key: MeetingCard] = [:]
  private var states: [String: [RoomMeetingState]] = [:]
  private var stateOrders: [String: Int] = [:]
  private var pending: [Key: Task<MeetingRead, Never>] = [:]
  private var free = MeetingCards.resolveLimit
  private var waiting: [CheckedContinuation<Void, Never>] = []
  private var gone: Set<Key> = []
  private var watchers: [UUID: AsyncStream<String>.Continuation] = [:]

  public init() {}

  public func card(eventId: String, roomId: String) -> MeetingCard? {
    cards[Key(roomId: roomId, eventId: eventId)]
  }

  public func keep(_ card: MeetingCard, eventId: String, roomId: String) {
    store(card, Key(roomId: roomId, eventId: eventId))
  }

  public func keep(_ read: MeetingRead, eventId: String, roomId: String) {
    keep(read, Key(roomId: roomId, eventId: eventId))
  }

  public func knownMeetings(roomId: String) -> [RoomMeeting]? {
    states[roomId]?.compactMap { state -> RoomMeeting? in
      switch state.content {
      case .meeting(let card):
        return RoomMeeting(stateKey: state.stateKey, card: card)
      case .pointer(let eventId):
        let key = Key(roomId: roomId, eventId: eventId)
        guard !gone.contains(key) else { return nil }
        return RoomMeeting(stateKey: state.stateKey, eventId: eventId, card: cards[key])
      }
    }
  }

  public func isGone(eventId: String, roomId: String) -> Bool {
    gone.contains(Key(roomId: roomId, eventId: eventId))
  }

  public func knownStates(roomId: String) -> [RoomMeetingState]? {
    states[roomId]
  }

  public func updates() -> AsyncStream<String> {
    let (updates, continuation) = AsyncStream<String>.makeStream()
    let id = UUID()
    watchers[id] = continuation
    continuation.onTermination = { _ in Task { await self.stopWatching(id) } }
    for roomId in states.keys.sorted() { continuation.yield(roomId) }
    return updates
  }

  public func states(roomId: String) -> [RoomMeetingState] {
    states[roomId] ?? []
  }

  public func keep(_ read: [RoomMeetingState], roomId: String, order: Int? = nil) {
    if let order {
      guard order >= stateOrders[roomId, default: 0] else { return }
      stateOrders[roomId] = order
    }
    let previous = states.updateValue(read, forKey: roomId)
    if previous != read { changed(roomId) }
  }

  public func add(_ state: RoomMeetingState, roomId: String) {
    states[roomId, default: []].insert(state, at: 0)
    changed(roomId)
  }

  public func remove(stateKey: String, roomId: String) {
    states[roomId]?.removeAll { $0.stateKey == stateKey }
    changed(roomId)
  }

  public var count: Int { cards.count + states.count }

  public func trimMemory() {
    cards = [:]
    states = [:]
    gone = []
  }

  public func resolve(
    eventId: String, roomId: String,
    load: @escaping @Sendable () async -> MeetingRead
  ) async -> MeetingRead {
    let key = Key(roomId: roomId, eventId: eventId)
    if let card = cards[key] { return .card(card) }
    if let task = pending[key] { return await task.value }
    let task = Task {
      await acquire()
      let read = await load()
      release()
      return read
    }
    pending[key] = task
    let read = await task.value
    pending[key] = nil
    keep(read, key)
    return read
  }

  public func reread(
    eventId: String, roomId: String, load: @escaping @Sendable () async -> MeetingRead
  ) async -> MeetingRead {
    let task = Task {
      await acquire()
      let read = await load()
      release()
      return read
    }
    let read = await task.value
    keep(read, eventId: eventId, roomId: roomId)
    return read
  }

  public func note(_ items: [TimelineItem], roomId: String) {
    for item in items {
      guard case .message(let message) = item.kind, let eventId = message.eventId else { continue }
      let key = Key(roomId: roomId, eventId: eventId)
      if message.body == .redacted {
        drop(key)
      } else if let meeting = message.meeting {
        store(meeting, key)
      } else if message.isEdited, cards[key] != nil {
        drop(key)
      }
    }
  }

  private func store(_ card: MeetingCard, _ key: Key) {
    gone.remove(key)
    let previous = cards.updateValue(card, forKey: key)
    if previous != card { changed(key.roomId) }
  }

  private func drop(_ key: Key) {
    let isPointedAt = states[key.roomId]?.contains { $0.content == .pointer(eventId: key.eventId) }
    let isNewlyGone = gone.insert(key).inserted
    guard cards.removeValue(forKey: key) != nil || isNewlyGone && isPointedAt == true
    else { return }
    changed(key.roomId)
  }

  private func keep(_ read: MeetingRead, _ key: Key) {
    switch read {
    case .card(let card): store(card, key)
    case .unavailable: drop(key)
    case .undecrypted, .failed: break
    }
  }

  private func changed(_ roomId: String) {
    for watcher in watchers.values { watcher.yield(roomId) }
  }

  private func stopWatching(_ id: UUID) {
    watchers[id] = nil
  }

  private func acquire() async {
    if free > 0 {
      free -= 1
    } else {
      await withCheckedContinuation { waiting.append($0) }
    }
  }

  private func release() {
    if waiting.isEmpty {
      free += 1
    } else {
      waiting.removeFirst().resume()
    }
  }
}
