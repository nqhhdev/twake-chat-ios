import Domain

struct ListStart {
  private var oldestMessageId: String?

  mutating func note(_ list: [TimelineItem], reachedStart: Bool) -> Bool {
    let previous = oldestMessageId
    oldestMessageId =
      list.first {
        if case .message = $0.kind { true } else { false }
      }?.id
    if list.contains(where: { $0.kind == .timelineStart }) { return true }
    guard let previous, !list.contains(where: { $0.id == previous }) else { return reachedStart }
    return false
  }
}
