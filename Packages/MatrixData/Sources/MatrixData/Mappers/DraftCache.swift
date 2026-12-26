import os

final class DraftCache: Sendable {
  private let drafts = OSAllocatedUnfairLock(initialState: [String: String?]())

  func draft(in roomId: String, read: () async throws -> String?) async -> String? {
    if let known = drafts.withLock({ $0[roomId] }) { return known }
    do { return keep(try await read(), in: roomId) } catch {
      return drafts.withLock { $0[roomId] ?? nil }
    }
  }

  func store(_ draft: String?, in roomId: String) {
    drafts.withLock { _ = $0.updateValue(draft, forKey: roomId) }
  }

  func forget(_ roomId: String) {
    drafts.withLock { _ = $0.removeValue(forKey: roomId) }
  }

  private func keep(_ found: String?, in roomId: String) -> String? {
    drafts.withLock { drafts in
      if let newer = drafts[roomId] { return newer }
      drafts.updateValue(found, forKey: roomId)
      return found
    }
  }
}
