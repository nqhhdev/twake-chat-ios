import Observation
import UIKit

@MainActor @Observable
final class PasteboardPictures: NSObject {
  private(set) var hasPictures = false
  @ObservationIgnored private let hasImages: @MainActor () -> Bool

  init(
    notifications: NotificationCenter = .default,
    hasImages: @escaping @MainActor () -> Bool = { UIPasteboard.general.hasImages }
  ) {
    self.hasImages = hasImages
    super.init()
    for name in [UIPasteboard.changedNotification, UIApplication.didBecomeActiveNotification] {
      notifications.addObserver(self, selector: #selector(refresh), name: name, object: nil)
    }
  }

  @objc func refresh() {
    let found = hasImages()
    if found != hasPictures { hasPictures = found }
  }
}
