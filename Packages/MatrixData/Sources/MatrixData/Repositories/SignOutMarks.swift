import Foundation

struct SignOutMarks: @unchecked Sendable {
  private static let key = "signedOutByApp"
  private static let lock = NSLock()

  let defaults: UserDefaults

  func contains(_ userId: String) -> Bool {
    Self.lock.withLock { all.contains(userId) }
  }

  func insert(_ userId: String) {
    Self.lock.withLock {
      guard !all.contains(userId) else { return }
      defaults.set(all + [userId], forKey: Self.key)
    }
  }

  func remove(_ userId: String) {
    Self.lock.withLock {
      guard all.contains(userId) else { return }
      defaults.set(all.filter { $0 != userId }, forKey: Self.key)
    }
  }

  private var all: [String] { defaults.stringArray(forKey: Self.key) ?? [] }
}
