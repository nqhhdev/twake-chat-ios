import Foundation

public struct IndexedRoom: Sendable, Equatable {
  public let identifier: String
  public let domain: String
  public let name: String
  public let picture: Data?
}

public protocol RoomSearchIndex: Sendable {
  func index(_ rooms: [IndexedRoom]) async throws
  func remove(identifiers: [String]) async throws
  func remove(domains: [String]) async throws
  func removeAll() async throws
}

public struct RoomIndexEnvironment: Sendable {
  let accounts: @Sendable () -> AccountList?
  let appLockIsOn: @Sendable () -> Bool?
  let changed: @Sendable () -> Void

  public init(
    accounts: @escaping @Sendable () -> AccountList?,
    appLockIsOn: @escaping @Sendable () -> Bool?,
    changed: @escaping @Sendable () -> Void
  ) {
    self.accounts = accounts
    self.appLockIsOn = appLockIsOn
    self.changed = changed
  }
}

public struct RoomIndexUpdate: Sendable {
  let rooms: [RoomIndexSnapshot.Room]
  let excluded: Set<String>
  let isComplete: Bool
  let isGone: @Sendable (String) async -> Bool

  public init(
    rooms: [RoomIndexSnapshot.Room], excluded: Set<String> = [], isComplete: Bool,
    isGone: @escaping @Sendable (String) async -> Bool = { _ in false }
  ) {
    self.rooms = rooms
    self.excluded = excluded
    self.isComplete = isComplete
    self.isGone = isGone
  }
}

public actor RoomIndexWriter {
  public typealias Builder =
    @Sendable ([String: RoomIndexSnapshot.Room]) async -> RoomIndexUpdate

  public static let debounce = Duration.seconds(5)

  private let store: RoomIndexStore
  private let index: any RoomSearchIndex
  private let environment: RoomIndexEnvironment
  private let sleep: @Sendable (Duration) async throws -> Void

  private var stored: RoomIndexSnapshot?
  private var builders: [String: (make: Builder, order: Int)] = [:]
  private var pending: Set<String> = []
  private var removedAccounts: [String: Int] = [:]
  private var goneRooms: [String: [String: Int]] = [:]
  private var checked: Set<String> = []
  private var order = 0
  private var worker: Task<Void, Never>?
  private var pause: Task<Void, Never>?
  private var isFlushing = false
  private var indexing: Task<Void, Never>?

  public init<C: Clock>(
    store: RoomIndexStore, index: any RoomSearchIndex, environment: RoomIndexEnvironment, clock: C
  ) where C.Duration == Duration {
    self.store = store
    self.index = index
    self.environment = environment
    sleep = { try await clock.sleep(for: $0) }
  }

  public func update(_ slot: AccountSlot, _ make: @escaping Builder) {
    order += 1
    builders[slot.id] = (make, order)
    schedule([slot.id])
  }

  public func remove(_ slot: AccountSlot) async {
    order += 1
    removedAccounts[slot.id] = order
    builders[slot.id] = nil
    pending.remove(slot.id)
    checked.remove(slot.id)
    var snapshot = current()
    snapshot.accounts.removeAll { $0.slot == slot.id }
    save(snapshot)
    enqueue { try await $0.remove(domains: [slot.id]) }
    environment.changed()
    await indexing?.value
  }

  public func removeRoom(_ roomId: String, in slot: AccountSlot) async {
    order += 1
    goneRooms[slot.id, default: [:]][roomId] = order
    var snapshot = current()
    guard let position = snapshot.accounts.firstIndex(where: { $0.slot == slot.id }) else { return }
    let userId = snapshot.accounts[position].userId
    snapshot.accounts[position].rooms.removeAll { $0.id == roomId }
    save(snapshot)
    if let identifier = WidgetLink(userId: userId, roomId: roomId).url?.absoluteString {
      enqueue { try await $0.remove(identifiers: [identifier]) }
    }
    environment.changed()
    await indexing?.value
  }

  public func privacyChanged() async {
    if isLocked {
      await purge()
    } else {
      schedule(Set(builders.keys))
    }
  }

  public func refresh() async {
    guard let appLockIsOn = environment.appLockIsOn() else { return }
    guard !appLockIsOn else { return await purge() }
    guard let listed = environment.accounts() else { return }
    var snapshot = current()
    let gone = snapshot.accounts.filter {
      listed.account(slot: AccountSlot(id: $0.slot))?.userId != $0.userId
    }.map(\.slot)
    guard !gone.isEmpty else { return }
    snapshot.accounts.removeAll { gone.contains($0.slot) }
    save(snapshot)
    enqueue { try await $0.remove(domains: gone) }
    environment.changed()
    await indexing?.value
  }

  public func flush() async {
    isFlushing = true
    pause?.cancel()
    await worker?.value
    isFlushing = false
    await indexing?.value
  }

  private var isLocked: Bool { environment.appLockIsOn() != false }

  private func purge() async {
    stored = RoomIndexSnapshot()
    store.delete()
    enqueue { try await $0.removeAll() }
    environment.changed()
    await indexing?.value
  }

  private func schedule(_ slots: Set<String>) {
    guard !slots.isEmpty else { return }
    pending.formUnion(slots)
    guard worker == nil else { return }
    startPause()
    worker = Task { await self.work() }
  }

  private func startPause() {
    let sleep = sleep
    pause = Task { try? await sleep(Self.debounce) }
  }

  private func work() async {
    while !pending.isEmpty {
      if !isFlushing { await pause?.value }
      let slots = pending
      pending = []
      for id in slots {
        await apply(id)
      }
      if !pending.isEmpty { startPause() }
    }
    worker = nil
  }

  private func apply(_ id: String) async {
    guard !isLocked, let builder = builders[id],
      let userId = environment.accounts()?.account(slot: AccountSlot(id: id))?.userId
    else { return }
    let known = Dictionary(
      (account(id, userId: userId)?.rooms ?? []).map { ($0.id, $0) },
      uniquingKeysWith: { first, _ in first })
    let update = await builder.make(known)
    var seen = update.excluded
    var rooms = update.rooms.filter { seen.insert($0.id).inserted }
    if !update.isComplete {
      var retained = (account(id, userId: userId)?.rooms ?? []).filter {
        seen.insert($0.id).inserted
      }
      if !checked.contains(id) {
        var left: Set<String> = []
        for room in retained where await update.isGone(room.id) { left.insert(room.id) }
        retained.removeAll { left.contains($0.id) }
        checked.insert(id)
      }
      rooms += retained
    }
    guard !isLocked, removedAccounts[id, default: 0] < builder.order,
      environment.accounts()?.account(slot: AccountSlot(id: id))?.userId == userId
    else { return }
    let gone = goneRooms[id] ?? [:]
    rooms.removeAll { gone[$0.id, default: 0] > builder.order }
    replace(RoomIndexSnapshot.Account(slot: id, userId: userId, rooms: rooms))
  }

  private func account(_ id: String, userId: String) -> RoomIndexSnapshot.Account? {
    current().accounts.first { $0.slot == id && $0.userId == userId }
  }

  private func current() -> RoomIndexSnapshot {
    if let stored { return stored }
    let loaded = store.load() ?? RoomIndexSnapshot()
    stored = loaded
    return loaded
  }

  private func replace(_ account: RoomIndexSnapshot.Account) {
    let previous = current()
    var snapshot = previous
    snapshot.accounts.removeAll { $0.slot == account.slot }
    snapshot.accounts.append(account)
    let before = entries(previous)
    let after = entries(snapshot)
    guard before != after else { return }
    let saved = save(snapshot)
    let kept = entries(saved)
    let removed = before.keys.filter { kept[$0] == nil }
    let changed = kept.compactMap { before[$0.key] == $0.value ? nil : $0.value }
    if !removed.isEmpty { enqueue { try await $0.remove(identifiers: removed.sorted()) } }
    if !changed.isEmpty {
      enqueue { try await $0.index(changed.sorted { $0.identifier < $1.identifier }) }
    }
    environment.changed()
  }

  private func entries(_ snapshot: RoomIndexSnapshot) -> [String: IndexedRoom] {
    var result: [String: IndexedRoom] = [:]
    for account in snapshot.accounts {
      for room in account.rooms {
        guard
          let identifier = WidgetLink(userId: account.userId, roomId: room.id).url?.absoluteString
        else { continue }
        result[identifier] = IndexedRoom(
          identifier: identifier, domain: account.slot, name: room.name, picture: room.picture)
      }
    }
    return result
  }

  @discardableResult
  private func save(_ snapshot: RoomIndexSnapshot) -> RoomIndexSnapshot {
    guard let encoded = snapshot.encoded(), (try? store.save(encoded.data)) != nil else {
      stored = RoomIndexSnapshot()
      store.delete()
      return RoomIndexSnapshot()
    }
    stored = encoded.snapshot
    return encoded.snapshot
  }

  private func enqueue(_ work: @escaping @Sendable (any RoomSearchIndex) async throws -> Void) {
    let previous = indexing
    let index = index
    indexing = Task {
      await previous?.value
      do { try await work(index) } catch { self.forgetStored() }
    }
  }

  private func forgetStored() {
    stored = RoomIndexSnapshot()
    store.delete()
  }
}
