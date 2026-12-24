import Domain

enum PinnedEvents {
  static func messages(in items: [TimelineItem], pinned ids: [String]) -> [TimelineMessage] {
    let order = Dictionary(
      ids.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
    var found: [(Int, TimelineMessage)] = []
    for case .message(let message) in items.map(\.kind) where message.body != .redacted {
      guard let id = message.eventId, let index = order[id] else { continue }
      found.append((index, message))
    }
    return found.sorted { $0.0 < $1.0 }.map(\.1)
  }
}
