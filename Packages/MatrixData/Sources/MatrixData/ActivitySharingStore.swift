import Domain
import Foundation
import MatrixRustSDK

protocol ActivityRoom: Sendable {
  func markRead(publicly: Bool) async throws
  func typingNotice(isTyping: Bool) async throws
}

extension Room: ActivityRoom {
  func markRead(publicly: Bool) async throws {
    try await markAsRead(receiptType: publicly ? .read : .readPrivate)
  }
}

struct ActivitySharingStore: Sendable {
  private static let lock = NSLock()

  let file: URL
  let access: any AccountDataAccess

  func shares() async -> Bool? {
    let type = ActivitySharing.accountDataType
    let synced = ActivitySharing.shares(
      fromContent: await access.storedAccountData(eventType: type))
    let saved = Self.lock.withLock { read() }
    if let known = ActivitySharing.known(synced: synced, saved: saved) {
      return keep(known, replacing: saved)
    }
    switch await access.serverAccountData(eventType: type) {
    case .content(let content):
      guard let answer = ActivitySharing.shares(fromContent: content) else { return nil }
      return keep(answer, replacing: saved)
    case .missing:
      return keep(true, replacing: saved)
    case .unavailable:
      return nil
    }
  }

  func policy() async -> ReceiptPolicy {
    ReceiptPolicy(sharesActivity: await shares())
  }

  func set(_ shares: Bool) async throws {
    let type = ActivitySharing.accountDataType
    let existing: String? =
      switch await access.serverAccountData(eventType: type) {
      case .content(let content): content
      case .missing: nil
      case .unavailable: await access.storedAccountData(eventType: type)
      }
    try await access.setAccountData(
      eventType: type, content: ActivitySharing.content(sharing: shares, merging: existing))
    Self.lock.withLock { write(shares) }
  }

  func markRead(_ room: any ActivityRoom) async throws {
    try await room.markRead(publicly: await policy().sendsPublicReceipts)
  }

  func setTyping(_ isTyping: Bool, in room: any ActivityRoom) async {
    guard isTyping else {
      try? await room.typingNotice(isTyping: false)
      return
    }
    if await policy().sendsTyping {
      try? await room.typingNotice(isTyping: true)
      if await policy().sendsTyping { return }
    }
    try? await room.typingNotice(isTyping: false)
  }

  private func keep(_ shares: Bool, replacing saved: Bool?) -> Bool {
    Self.lock.withLock {
      let current = read()
      guard current == saved else { return current ?? shares }
      if current != shares { write(shares) }
      return shares
    }
  }

  private func read() -> Bool? {
    guard let data = try? Data(contentsOf: file) else { return nil }
    return try? JSONDecoder().decode(Bool.self, from: data)
  }

  private func write(_ shares: Bool) {
    try? JSONEncoder().encode(shares).write(to: file, options: .atomic)
  }
}

extension MatrixAuthenticationRepository {
  nonisolated var activitySharing: ActivitySharingStore {
    ActivitySharingStore(
      file: messageIndexURL.deletingLastPathComponent()
        .appending(path: "activity-sharing.json", directoryHint: .notDirectory),
      access: SDKAccountDataAccess(client: { await self.clientProxy?.client }))
  }
}
