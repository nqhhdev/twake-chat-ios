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
  private var pending: [Key: Task<MeetingRead, Never>] = [:]
  private var free = MeetingCards.resolveLimit
  private var waiting: [CheckedContinuation<Void, Never>] = []

  public init() {}

  public func card(eventId: String, roomId: String) -> MeetingCard? {
    cards[Key(roomId: roomId, eventId: eventId)]
  }

  public func keep(_ card: MeetingCard, eventId: String, roomId: String) {
    cards[Key(roomId: roomId, eventId: eventId)] = card
  }

  public func states(roomId: String) -> [RoomMeetingState] {
    states[roomId] ?? []
  }

  public func keep(_ read: [RoomMeetingState], roomId: String) {
    states[roomId] = read
  }

  public func add(_ state: RoomMeetingState, roomId: String) {
    states[roomId, default: []].insert(state, at: 0)
  }

  public func remove(stateKey: String, roomId: String) {
    states[roomId]?.removeAll { $0.stateKey == stateKey }
  }

  public var count: Int { cards.count + states.count }

  public func trimMemory() {
    cards = [:]
    states = [:]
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
    if let card = read.card { cards[key] = card }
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
    let key = Key(roomId: roomId, eventId: eventId)
    switch read {
    case .card(let card): cards[key] = card
    case .unavailable: cards[key] = nil
    case .undecrypted, .failed: break
    }
    return read
  }

  public func note(_ items: [TimelineItem], roomId: String) {
    for item in items {
      guard case .message(let message) = item.kind, let eventId = message.eventId else { continue }
      let key = Key(roomId: roomId, eventId: eventId)
      guard cards[key] != nil else { continue }
      if message.body == .redacted {
        cards[key] = nil
      } else if message.isEdited {
        cards[key] = message.meeting
      }
    }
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
