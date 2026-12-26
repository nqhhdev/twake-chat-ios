import SwiftUI
import UIKit

struct SwipeToReplyPan: UIGestureRecognizerRepresentable {
  let isEnabled: Bool
  let onChanged: (CGFloat) -> Void
  let onEnded: (_ isCancelled: Bool) -> Void

  static func begins(velocity: CGPoint) -> Bool {
    velocity.x < 0 && -velocity.x > abs(velocity.y) * 1.5
  }

  func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
    Coordinator(converter: converter)
  }

  func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
    let pan = UIPanGestureRecognizer()
    pan.maximumNumberOfTouches = 1
    pan.delegate = context.coordinator
    pan.isEnabled = isEnabled
    return pan
  }

  func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) {
    pan.isEnabled = isEnabled
  }

  func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
    switch pan.state {
    case .began, .changed: onChanged(context.converter.localTranslation?.x ?? 0)
    case .ended: onEnded(false)
    case .cancelled, .failed: onEnded(true)
    default: break
    }
  }

  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    private let converter: CoordinateSpaceConverter

    init(converter: CoordinateSpaceConverter) {
      self.converter = converter
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      SwipeToReplyPan.begins(velocity: converter.localVelocity ?? .zero)
    }
  }
}
