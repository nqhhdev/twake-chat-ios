import CoreGraphics

struct ReadingPlace: Equatable {
  let rowId: String
  let anchorY: CGFloat
}

extension VisibleRows {
  private static let readableHeight: CGFloat = 8

  static func anchorY(
    distance: CGFloat, rowHeight: CGFloat, viewportHeight: CGFloat
  ) -> CGFloat {
    let room = viewportHeight - rowHeight
    guard abs(room) >= 1 else { return 0 }
    return min(max(distance / room, 0), 1)
  }

  func onScreen(_ rowIds: [String]) -> [String] {
    rowIds.filter { id in
      guard ids.contains(id), let frame = frames[id] else { return false }
      return frame.maxY > viewport.minY + Self.readableHeight && frame.minY < viewport.maxY
    }
  }

  func readingPlace(messages: [String], old: [String], new: [String]) -> ReadingPlace? {
    let kept = Set(messages)
    let oldest = old.first(where: kept.contains)
    let shown = onScreen(messages)
    let candidates = shown.filter { $0 != oldest } + shown.filter { $0 == oldest }
    guard let id = candidates.first(where: keepsItsDistance) ?? candidates.first,
      let frame = frames[id], let oldIndex = old.firstIndex(of: id),
      let newIndex = new.firstIndex(of: id), newIndex > oldIndex
    else { return nil }
    let anchorY = Self.anchorY(
      distance: frame.minY - viewport.minY, rowHeight: frame.height,
      viewportHeight: viewport.height)
    return ReadingPlace(rowId: id, anchorY: anchorY)
  }

  func placeToSave(messages: [String]) -> (rowId: String, offset: Double)? {
    let shown = onScreen(messages)
    guard let id = shown.first(where: keepsItsDistance) ?? shown.first, let frame = frames[id]
    else { return nil }
    return (id, Double((frame.minY - viewport.minY).rounded()))
  }

  private func keepsItsDistance(_ rowId: String) -> Bool {
    guard let frame = frames[rowId] else { return false }
    let distance = frame.minY - viewport.minY
    let room = viewport.height - frame.height
    return distance >= min(0, room) && distance <= max(0, room)
  }
}
