import AppShared
import Domain
import Foundation

@MainActor
public final class LeftoverStoreSweep {
  private let registry: AccountRegistry
  private let sessionStore: @Sendable (AccountSlot) -> KeychainSessionStore
  private let removeStore: @Sendable (URL) throws -> Void
  private var claimed: Set<AccountSlot> = []

  public convenience init(
    registry: AccountRegistry,
    sessionStore: @escaping @Sendable (AccountSlot) -> KeychainSessionStore
  ) {
    self.init(
      registry: registry, sessionStore: sessionStore,
      removeStore: { try FileManager.default.removeItem(at: $0) })
  }

  init(
    registry: AccountRegistry,
    sessionStore: @escaping @Sendable (AccountSlot) -> KeychainSessionStore,
    removeStore: @escaping @Sendable (URL) throws -> Void
  ) {
    self.registry = registry
    self.sessionStore = sessionStore
    self.removeStore = removeStore
  }

  public func claim(_ slot: AccountSlot) {
    claimed.insert(slot)
  }

  public func run() async {
    for slot in registry.slotsWithStores() {
      guard let list = registry.load() else { return }
      guard list.account(slot: slot) == nil, !claimed.contains(slot) else { continue }
      await remove(slot)
    }
  }

  private func remove(_ slot: AccountSlot) async {
    let store = registry.storeDirectory(for: slot)
    let outgoing = OutgoingFiles.directory(for: slot.id)
    let repository = MatrixAuthenticationRepository(
      storeDirectory: store, sessionStore: sessionStore(slot), outgoingDirectory: outgoing,
      removeStore: removeStore, restoreClient: nil)
    let removal = Task {
      if await repository.removeStoreIfSignedOut() { OutgoingFiles.discard(outgoing) }
    }
    RetiringClients.add(removal, at: store)
    await removal.value
  }
}
