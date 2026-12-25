import Foundation

struct SignOutMarks: @unchecked Sendable {
  private struct Mark: Equatable {
    let slot: String
    let userId: String
    let deviceId: String

    var fields: [String] { [slot, userId, deviceId] }
  }

  private static let key = "signedOutByApp"
  private static let lock = NSLock()

  let defaults: UserDefaults
  let slot: String

  func contains(userId: String, deviceId: String) -> Bool {
    Self.lock.withLock { all.contains { $0.userId == userId && $0.deviceId == deviceId } }
  }

  func containsSession(ofUser userId: String) -> Bool {
    Self.lock.withLock { all.contains { $0.slot == slot && $0.userId == userId } }
  }

  func insert(userId: String, deviceId: String) {
    let mark = Mark(slot: slot, userId: userId, deviceId: deviceId)
    Self.lock.withLock {
      guard !all.contains(mark) else { return }
      save(all + [mark])
    }
  }

  func remove(userId: String) {
    Self.lock.withLock {
      save(all.filter { $0.slot != slot || $0.userId != userId })
    }
  }

  private var all: [Mark] {
    (defaults.array(forKey: Self.key) as? [[String]] ?? []).compactMap {
      $0.count == 3 ? Mark(slot: $0[0], userId: $0[1], deviceId: $0[2]) : nil
    }
  }

  private func save(_ marks: [Mark]) {
    guard marks != all else { return }
    defaults.set(marks.map(\.fields), forKey: Self.key)
  }
}
