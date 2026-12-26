import SwiftUI

struct ReadingPlace: Equatable {
  let rowId: String
  let anchorY: CGFloat
}

extension VisibleRows {
  private static let readableHeight: CGFloat = 8

  static func viewport(visible: CGRect, insets: EdgeInsets) -> CGRect {
    CGRect(
      x: visible.minX, y: visible.minY + insets.top, width: visible.width,
      height: max(0, visible.height - insets.top - insets.bottom))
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
    let places = (shown.filter { $0 != oldest } + shown.filter { $0 == oldest }).compactMap {
      id -> ReadingPlace? in
      guard let frame = frames[id] else { return nil }
      let room = viewport.height - frame.height
      return ReadingPlace(rowId: id, anchorY: room == 0 ? 0 : (frame.minY - viewport.minY) / room)
    }
    guard let place = places.first(where: { (0...1).contains($0.anchorY) }) ?? places.first,
      let oldIndex = old.firstIndex(of: place.rowId),
      let newIndex = new.firstIndex(of: place.rowId), newIndex > oldIndex
    else { return nil }
    return place
  }
}
