import Foundation

public final class MemoryWarnings: @unchecked Sendable {
  public static let name = Notification.Name("UIApplicationDidReceiveMemoryWarningNotification")

  private let center: NotificationCenter
  private let lock = NSLock()
  private var token: (any NSObjectProtocol)?

  public init(_ center: NotificationCenter = .default) {
    self.center = center
  }

  public func follow(_ trim: @escaping @Sendable () -> Void) {
    let observer = center.addObserver(forName: Self.name, object: nil, queue: nil) { _ in trim() }
    lock.withLock {
      if let token { center.removeObserver(token) }
      token = observer
    }
  }

  deinit {
    if let token { center.removeObserver(token) }
  }
}
