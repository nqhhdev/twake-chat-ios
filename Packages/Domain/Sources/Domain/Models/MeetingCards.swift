public actor MeetingCards {
  public static let resolveLimit = 4

  private struct Key: Hashable {
    let roomId: String
    let eventId: String
  }

  private var cards: [Key: MeetingCard] = [:]
  private var states: [String: [RoomMeetingState]] = [:]
  private var pending: [Key: Task<MeetingCard?, Never>] = [:]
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

  public func resolve(
    eventId: String, roomId: String,
    load: @escaping @Sendable () async -> MeetingCard?
  ) async -> MeetingCard? {
    let key = Key(roomId: roomId, eventId: eventId)
    if let card = cards[key] { return card }
    if let task = pending[key] { return await task.value }
    let task = Task {
      await acquire()
      let card = await load()
      release()
      return card
    }
    pending[key] = task
    let card = await task.value
    pending[key] = nil
    if let card { cards[key] = card }
    return card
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
