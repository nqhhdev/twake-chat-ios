import CoreGraphics

struct ScrollExtent: Equatable {
  var visible = CGRect.zero
  var contentHeight: CGFloat = 0

  var showsNothing: Bool {
    contentHeight > 0 && (visible.minY >= contentHeight || visible.maxY <= 0)
  }
}

final class LatestScrollExtent {
  var value = ScrollExtent()
  var tries = 0
}

enum EmptyScreenReturn: Equatable {
  case toThePlace, toTheNewest

  static let lastTry = 3

  static func step(onTry number: Int) -> EmptyScreenReturn? {
    guard number <= lastTry else { return nil }
    return number < lastTry ? .toThePlace : .toTheNewest
  }
}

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

  func isOnScreen(_ rowId: String) -> Bool {
    guard let frame = frames[rowId] else { return false }
    return frame.maxY > viewport.minY + Self.readableHeight && frame.minY < viewport.maxY
  }

  func onScreen(_ rowIds: [String]) -> [String] {
    rowIds.filter(isOnScreen)
  }

  func readingPlace(messages: [String], old: [String], new: [String]) -> ReadingPlace? {
    let kept = Set(messages)
    let oldest = old.first(where: kept.contains)
    let shown = onScreen(messages)
    let candidates = shown.filter { $0 != oldest } + shown.filter { $0 == oldest }
    guard let id = candidates.first(where: keepsItsDistance) ?? candidates.first,
      let frame = frames[id], let oldIndex = old.firstIndex(of: id),
      let newIndex = new.firstIndex(of: id), newIndex != oldIndex
    else { return nil }
    let anchorY = Self.anchorY(
      distance: frame.minY - viewport.minY, rowHeight: frame.height,
      viewportHeight: viewport.height)
    return ReadingPlace(rowId: id, anchorY: anchorY)
  }

  static func restoreAnchorY(
    distance: CGFloat, rowHeight: CGFloat, viewportHeight: CGFloat
  ) -> CGFloat {
    let room = viewportHeight - rowHeight
    guard room <= -1 else {
      return anchorY(distance: distance, rowHeight: rowHeight, viewportHeight: viewportHeight)
    }
    return max(distance / room, 0)
  }

  func placeToSave(messages: [String]) -> (rowId: String, offset: Double)? {
    let shown = onScreen(messages)
    let tall = shown.first.flatMap { frames[$0] }.map { $0.height > viewport.height } ?? false
    let chosen = tall ? shown.first : shown.first(where: keepsItsDistance) ?? shown.first
    guard let id = chosen, let frame = frames[id]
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
