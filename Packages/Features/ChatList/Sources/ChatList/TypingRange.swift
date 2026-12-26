struct TypingRange {
  static let margin = 10

  var openRoomId: String?
  private var appearances: [String: Int] = [:]
  private var lastShown: Set<String> = []

  mutating func appeared(_ roomId: String) {
    appearances[roomId, default: 0] += 1
  }

  mutating func disappeared(_ roomId: String) {
    let left = (appearances[roomId] ?? 0) - 1
    appearances[roomId] = left > 0 ? left : nil
  }

  mutating func rooms(in order: [String]) -> Set<String> {
    if !appearances.isEmpty {
      var range = Set(appearances.keys)
      for (index, id) in order.enumerated() where appearances[id] != nil {
        range.formUnion(
          order[max(0, index - Self.margin)...min(order.count - 1, index + Self.margin)])
      }
      lastShown = range
    }
    guard let openRoomId else { return lastShown }
    return lastShown.union([openRoomId])
  }
}
