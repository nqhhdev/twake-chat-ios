import CoreGraphics

struct MissedScroll: Equatable {
  let rowId: String
  let anchorY: CGFloat

  static func arming(rowId: String, anchorY: CGFloat, isDragging: Bool) -> MissedScroll? {
    isDragging ? nil : MissedScroll(rowId: rowId, anchorY: anchorY)
  }

  func fires(shown: Set<String>) -> Bool { !shown.contains(rowId) }
}
