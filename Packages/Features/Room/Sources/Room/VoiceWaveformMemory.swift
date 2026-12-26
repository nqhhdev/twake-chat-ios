import Domain
import UIKit

@MainActor
enum VoiceWaveformMemory {
  static let shared = follow(.shared)

  static func follow(
    _ cache: VoiceWaveformCache, notifications: NotificationCenter = .default
  ) -> any NSObjectProtocol {
    notifications.addObserver(
      forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil
    ) { [weak cache] _ in cache?.removeAll() }
  }
}
