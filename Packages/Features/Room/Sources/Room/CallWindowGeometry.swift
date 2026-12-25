import CoreGraphics

enum CallWindowCorner: CaseIterable, Sendable {
  case topLeading
  case topTrailing
  case bottomLeading
  case bottomTrailing

  var isTop: Bool { self == .topLeading || self == .topTrailing }
  var isLeading: Bool { self == .topLeading || self == .bottomLeading }
}

struct CallWindowGeometry: Equatable, Sendable {
  struct Insets: Equatable, Sendable {
    var top: CGFloat = 0
    var leading: CGFloat = 0
    var bottom: CGFloat = 0
    var trailing: CGFloat = 0
  }

  static let preferredSize = CGSize(width: 120, height: 180)
  static let minimumHeight: CGFloat = 66
  static let margin: CGFloat = 16
  static let navigationBarHeight: CGFloat = 56
  static let composerHeight: CGFloat = 96

  var bounds = CGSize.zero
  var safeArea = Insets()
  var keyboardOverlap: CGFloat = 0

  private var lowestEdge: CGFloat {
    bounds.height - max(safeArea.bottom, keyboardOverlap) - Self.composerHeight
  }

  private var highestEdge: CGFloat { safeArea.top + Self.navigationBarHeight }

  var size: CGSize {
    let height = min(
      Self.preferredSize.height, max(Self.minimumHeight, lowestEdge - highestEdge))
    return CGSize(
      width: height * Self.preferredSize.width / Self.preferredSize.height, height: height)
  }

  func frame(at corner: CallWindowCorner) -> CGRect {
    let size = size
    let lowest = max(safeArea.top, lowestEdge - size.height)
    let x =
      corner.isLeading
      ? safeArea.leading + Self.margin
      : bounds.width - safeArea.trailing - Self.margin - size.width
    let y = corner.isTop ? min(highestEdge, lowest) : lowest
    return CGRect(origin: CGPoint(x: x, y: y), size: size)
  }

  func corner(nearest point: CGPoint) -> CallWindowCorner {
    CallWindowCorner.allCases.min { distance(point, to: $0) < distance(point, to: $1) }
      ?? .bottomTrailing
  }

  private func distance(_ point: CGPoint, to corner: CallWindowCorner) -> CGFloat {
    let frame = frame(at: corner)
    return hypot(point.x - frame.midX, point.y - frame.midY)
  }

  static func keyboardOverlap(of keyboard: CGRect, in bounds: CGSize) -> CGFloat {
    guard keyboard.height > 0, keyboard.minY < bounds.height, keyboard.maxY >= bounds.height - 1
    else { return 0 }
    return bounds.height - keyboard.minY
  }
}
