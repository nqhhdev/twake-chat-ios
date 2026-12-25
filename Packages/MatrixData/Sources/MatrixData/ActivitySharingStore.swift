import Domain
import Foundation
import MatrixRustSDK

typealias SentReceipt = ReceiptType

protocol ActivityRoom: Sendable {
  func markAsRead(receiptType: ReceiptType) async throws
  func typingNotice(isTyping: Bool) async throws
  func setUnreadFlag(newValue: Bool) async throws
  func isMarkedUnread() async -> Bool
}

extension Room: ActivityRoom {
  func isMarkedUnread() async -> Bool {
    (try? await roomInfo())?.isMarkedUnread == true
  }
}

protocol ReceiptTimeline: Sendable {
  func markAsRead(receiptType: ReceiptType) async throws
}

extension Timeline: ReceiptTimeline {}

actor ActivitySharingLoader {
  private let startPause: @Sendable () -> @Sendable () -> Bool
  private var isPaused: (@Sendable () -> Bool)?
  private var current: (id: UUID, task: Task<Bool?, Never>)?

  init(clock: any Clock<Duration> = ContinuousClock(), pause: Duration = .seconds(30)) {
    startPause = { Self.deadline(clock, after: pause) }
  }

  func load(
    ignoringPause: Bool, fetch: @escaping @Sendable () async -> Bool?,
    keep: @escaping @Sendable (Bool) -> Bool
  ) -> Task<Bool?, Never>? {
    if let current { return current.task }
    if !ignoringPause, isPaused?() == true { return nil }
    let id = UUID()
    let task = Task { () -> Bool? in
      let answer = await fetch()
      return self.finish(id, answer, keep)
    }
    current = (id, task)
    return task
  }

  func settled() async {
    _ = await current?.task.value
  }

  func discard() {
    current = nil
    isPaused = nil
  }

  private func finish(_ id: UUID, _ answer: Bool?, _ keep: @Sendable (Bool) -> Bool) -> Bool? {
    guard current?.id == id else { return nil }
    current = nil
    isPaused = answer == nil ? startPause() : nil
    return answer.map(keep)
  }

  private static func deadline<C: Clock<Duration>>(_ clock: C, after pause: Duration)
    -> @Sendable () -> Bool
  {
    let end = clock.now.advanced(by: pause)
    return { clock.now < end }
  }
}

struct ActivitySharingStore: Sendable {
  private static let lock = NSLock()

  let file: URL
  let access: any AccountDataAccess
  let loader: ActivitySharingLoader

  func shares() async -> Bool? {
    let local = await local()
    if let known = local.known { return known }
    return await load(replacing: local.saved, ignoringPause: true)?.value
  }

  func policy() async -> ReceiptPolicy {
    let local = await local()
    if local.known == nil {
      _ = await load(replacing: local.saved, ignoringPause: false)
    }
    return ReceiptPolicy(sharesActivity: local.known)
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
    await loader.discard()
    Self.lock.withLock { write(shares) }
  }

  func markRead(_ room: any ActivityRoom) async throws {
    let publicly = await policy().sendsPublicReceipts
    try await room.markAsRead(receiptType: publicly ? .read : .readPrivate)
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

  private func local() async -> (known: Bool?, saved: Bool?) {
    let synced = ActivitySharing.shares(
      fromContent: await access.storedAccountData(eventType: ActivitySharing.accountDataType))
    let saved = Self.lock.withLock { read() }
    guard let known = ActivitySharing.known(synced: synced, saved: saved) else {
      return (nil, saved)
    }
    return (keep(known, replacing: saved), saved)
  }

  private func load(replacing saved: Bool?, ignoringPause: Bool) async -> Task<Bool?, Never>? {
    await loader.load(
      ignoringPause: ignoringPause,
      fetch: {
        switch await access.serverAccountData(eventType: ActivitySharing.accountDataType) {
        case .content(let content): ActivitySharing.shares(fromContent: content)
        case .missing: true
        case .unavailable: nil
        }
      },
      keep: { keep($0, replacing: saved) })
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
      access: SDKAccountDataAccess(client: { await self.clientProxy?.client }),
      loader: sharingLoader)
  }
}
