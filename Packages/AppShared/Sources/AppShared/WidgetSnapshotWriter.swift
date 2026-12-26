import Foundation

public struct WidgetEnvironment: Sendable {
  let accounts: @Sendable () -> AccountList?
  let appLockIsOn: @Sendable () -> Bool?
  let showsPreviews: @Sendable () -> Bool
  let count: @Sendable (AccountSlot) -> Int?
  let reload: @Sendable () -> Void

  public init(
    accounts: @escaping @Sendable () -> AccountList?,
    appLockIsOn: @escaping @Sendable () -> Bool?,
    showsPreviews: @escaping @Sendable () -> Bool,
    count: @escaping @Sendable (AccountSlot) -> Int?,
    reload: @escaping @Sendable () -> Void
  ) {
    self.accounts = accounts
    self.appLockIsOn = appLockIsOn
    self.showsPreviews = showsPreviews
    self.count = count
    self.reload = reload
  }
}

private final class Scrubs: @unchecked Sendable {
  var counts: [String: Int] = [:]
  var unapplied: Set<String> = []
}

public actor WidgetSnapshotWriter {
  public typealias Builder = @Sendable () async -> WidgetSnapshot.Account?

  public static let debounce = Duration.seconds(2)
  public static let reloadInterval = Duration.seconds(15)

  private let store: WidgetSnapshotStore
  private let environment: WidgetEnvironment
  private let now: @Sendable () -> Duration
  private let sleep: @Sendable (Duration) async throws -> Void

  private var entries: [String: WidgetSnapshot.Account]?
  private var pending: [String: (make: Builder, scrubs: Int)] = [:]
  private let scrubs = Scrubs()
  private var removals: [String: Int] = [:]
  private var worker: Task<Void, Never>?
  private var pause: Task<Void, Never>?
  private var isFlushing = false
  private var lastReload: Duration?
  private var trailingReload: Task<Void, Never>?

  public init<C: Clock>(
    store: WidgetSnapshotStore, environment: WidgetEnvironment, clock: C
  ) where C.Duration == Duration {
    self.store = store
    self.environment = environment
    let start = clock.now
    now = { start.duration(to: clock.now) }
    sleep = { try await clock.sleep(for: $0) }
  }

  public func update(_ slot: AccountSlot, _ make: @escaping Builder) {
    pending[slot.id] = (make, scrubCount(slot.id))
    guard worker == nil else { return }
    startPause()
    worker = Task { await self.work() }
  }

  public func remove(_ slot: AccountSlot) {
    var known = knownEntries()
    if environment.accounts()?.account(slot: slot) == nil {
      known[slot.id] = nil
    } else {
      known[slot.id]?.rooms = []
      known[slot.id]?.favourites = []
    }
    entries = known
    pending[slot.id] = nil
    removals[slot.id, default: 0] += 1
    write(atOnce: true)
  }

  public nonisolated func scrub(_ slot: AccountSlot? = nil) {
    store.lock.lock()
    defer { store.lock.unlock() }
    if let slot {
      scrubs.counts[slot.id, default: 0] += 1
      scrubs.unapplied.insert(slot.id)
    }
    guard let stored = store.data() else { return }
    guard var snapshot = WidgetSnapshot.decoded(from: stored) else {
      if store.delete() { environment.reload() }
      return
    }
    for index in snapshot.accounts.indices where snapshot.accounts[index].slot == slot?.id {
      snapshot.accounts[index].rooms = []
      snapshot.accounts[index].favourites = []
    }
    if let list = environment.accounts() {
      snapshot.accounts.removeAll { account in
        guard let record = list.account(slot: AccountSlot(id: account.slot)) else { return true }
        return account.userId != nil && account.userId != record.userId
      }
    }
    let data = snapshot.applying(
      appLockIsOn: environment.appLockIsOn(), showsPreviews: environment.showsPreviews()
    ).encoded()
    if snapshot.accounts.isEmpty || data == nil {
      if store.delete() { environment.reload() }
    } else if let data, data != stored {
      save(data)
      environment.reload()
    }
  }

  public func privacyChanged() {
    write(atOnce: true)
  }

  public func refresh() {
    write(atOnce: false)
  }

  public func flush() async {
    isFlushing = true
    pause?.cancel()
    await worker?.value
    isFlushing = false
    write(atOnce: false)
    await trailingReload?.value
  }

  private func startPause() {
    let sleep = sleep
    pause = Task { try? await sleep(Self.debounce) }
  }

  private func work() async {
    while !pending.isEmpty {
      if !isFlushing { await pause?.value }
      let builders = pending
      pending = [:]
      for (id, builder) in builders {
        let removed = removals[id]
        guard let account = await builder.make(), removals[id] == removed, account.slot == id,
          isListed(account), accepts(id, scrubs: builder.scrubs)
        else { continue }
        var known = knownEntries()
        known[id] = account
        entries = known
      }
      write(atOnce: false)
      if !pending.isEmpty { startPause() }
    }
    worker = nil
  }

  private func scrubCount(_ id: String) -> Int {
    store.lock.withLock { scrubs.counts[id, default: 0] }
  }

  private func accepts(_ id: String, scrubs asked: Int) -> Bool {
    store.lock.withLock {
      guard scrubs.counts[id, default: 0] == asked else { return false }
      scrubs.unapplied.remove(id)
      return true
    }
  }

  private func isListed(_ account: WidgetSnapshot.Account) -> Bool {
    environment.accounts()?.account(slot: AccountSlot(id: account.slot))?.userId == account.userId
  }

  private func knownEntries() -> [String: WidgetSnapshot.Account] {
    if let entries { return entries }
    let stored = store.load()?.accounts ?? []
    return Dictionary(stored.map { ($0.slot, $0) }, uniquingKeysWith: { _, last in last })
  }

  private nonisolated func save(_ data: Data) {
    do {
      try store.save(data)
    } catch {
      store.delete()
    }
  }

  private func write(atOnce: Bool) {
    store.lock.lock()
    defer { store.lock.unlock() }
    guard let listed = environment.accounts()?.accounts else { return }
    var known = knownEntries()
    for id in scrubs.unapplied {
      known[id]?.rooms = []
      known[id]?.favourites = []
    }
    scrubs.unapplied = []
    entries = known
    let accounts = listed.compactMap { record -> WidgetSnapshot.Account? in
      let count = environment.count(record.slot)
      if var entry = known[record.slot.id], entry.userId == nil || entry.userId == record.userId {
        entry.userId = record.userId
        entry.unreadTotal = count ?? entry.unreadTotal
        return entry
      }
      return count.map {
        WidgetSnapshot.Account(slot: record.slot.id, userId: record.userId, unreadTotal: $0)
      }
    }
    guard !accounts.isEmpty else {
      if store.delete() { reload(atOnce: atOnce) }
      return
    }
    let snapshot = WidgetSnapshot(accounts: accounts).applying(
      appLockIsOn: environment.appLockIsOn(), showsPreviews: environment.showsPreviews())
    guard let data = snapshot.encoded() else {
      if store.delete() { reload(atOnce: atOnce) }
      return
    }
    guard data != store.data() else { return }
    save(data)
    reload(atOnce: atOnce)
  }

  private func reload(atOnce: Bool) {
    let time = now()
    let wait = lastReload.map { $0 + Self.reloadInterval - time } ?? .zero
    if atOnce || wait <= .zero {
      trailingReload?.cancel()
      trailingReload = nil
      lastReload = time
      environment.reload()
    } else if trailingReload == nil {
      let sleep = sleep
      trailingReload = Task {
        do { try await sleep(wait) } catch { return }
        self.reloadNow()
      }
    }
  }

  private func reloadNow() {
    guard !Task.isCancelled else { return }
    trailingReload = nil
    lastReload = now()
    environment.reload()
  }
}
