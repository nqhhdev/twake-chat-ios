import Foundation

struct GifRules: Sendable {
  private static let lock = NSLock()

  let file: URL

  func remembered(_ roomId: String) -> Bool? {
    Self.lock.withLock { read()[roomId] }
  }

  func remember(_ isEnabled: Bool, roomId: String) {
    Self.lock.withLock {
      var rules = read()
      guard rules[roomId] != isEnabled else { return }
      rules[roomId] = isEnabled
      try? JSONEncoder().encode(rules).write(to: file, options: .atomic)
    }
  }

  func forget() {
    Self.lock.withLock { try? FileManager.default.removeItem(at: file) }
  }

  private func read() -> [String: Bool] {
    guard let data = try? Data(contentsOf: file) else { return [:] }
    return (try? JSONDecoder().decode([String: Bool].self, from: data)) ?? [:]
  }
}

extension MatrixAuthenticationRepository {
  nonisolated var gifRules: GifRules {
    GifRules(
      file: messageIndexURL.deletingLastPathComponent()
        .appending(path: "gif-rules.json", directoryHint: .notDirectory))
  }
}
