import Foundation

struct ThreadDraft: Codable, Hashable, Sendable {
  let roomId: String
  let threadRoot: String
}

struct ThreadDrafts: Sendable {
  private static let lock = NSLock()

  let file: URL

  func record(_ draft: ThreadDraft, isSaved: Bool) {
    Self.lock.withLock {
      var drafts = read()
      let changed =
        isSaved ? drafts.insert(draft).inserted : drafts.remove(draft) != nil
      guard changed else { return }
      try? JSONEncoder().encode(drafts).write(to: file, options: .atomic)
    }
  }

  func all() -> Set<ThreadDraft> {
    Self.lock.withLock { read() }
  }

  private func read() -> Set<ThreadDraft> {
    guard let data = try? Data(contentsOf: file) else { return [] }
    return (try? JSONDecoder().decode(Set<ThreadDraft>.self, from: data)) ?? []
  }
}

extension MatrixAuthenticationRepository {
  nonisolated var threadDrafts: ThreadDrafts {
    ThreadDrafts(
      file: messageIndexURL.deletingLastPathComponent()
        .appending(path: "thread-drafts.json", directoryHint: .notDirectory))
  }
}
