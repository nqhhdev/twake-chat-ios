import AppShared
import Domain
import DomainTestSupport
import Foundation
import Security
import Testing
import os

@testable import MatrixData

@MainActor
struct LeftoverStoreSweepTests {
  private let group: String
  private let items = InMemoryKeychainItems()
  private let root: URL
  private let registry: AccountRegistry
  private let first = AccountSlot(id: "00000000-0000-4000-8000-000000000000")
  private let second = AccountSlot(id: "ffffffff-ffff-4fff-bfff-ffffffffffff")

  init() throws {
    group = try #require(
      Bundle.main.object(forInfoDictionaryKey: "KeychainAccessGroup") as? String)
    root = FileManager.default.temporaryDirectory.appending(
      path: "LeftoverStoreSweepTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    registry = AccountRegistry(containerURL: root)
  }

  private func cleanUp() {
    try? FileManager.default.removeItem(at: root)
  }

  private func sessionStore(
    _ slot: AccountSlot, items: any KeychainItems
  ) -> KeychainSessionStore {
    KeychainSessionStore(
      service: "app.twake.ios.chat.tests.leftover-sweep", accessGroup: group,
      account: slot.keychainAccount, items: items)
  }

  private func sweep(
    items: (any KeychainItems)? = nil,
    removalExecutor: (any TaskExecutor)? = nil,
    removeStore: @escaping @Sendable (URL) throws -> Void = {
      try FileManager.default.removeItem(at: $0)
    }
  ) -> LeftoverStoreSweep {
    let items = items ?? self.items
    let group = group
    return LeftoverStoreSweep(
      registry: registry,
      sessionStore: {
        KeychainSessionStore(
          service: "app.twake.ios.chat.tests.leftover-sweep", accessGroup: group,
          account: $0.keychainAccount, items: items)
      },
      removalExecutor: removalExecutor,
      removeStore: removeStore)
  }

  private func data(_ slot: AccountSlot) -> URL {
    registry.storeDirectory(for: slot).appending(path: "message-index.sqlite3")
  }

  private func writeStore(_ slot: AccountSlot) throws {
    try FileManager.default.createDirectory(
      at: registry.storeDirectory(for: slot), withIntermediateDirectories: true)
    try Data("x".utf8).write(to: data(slot))
  }

  private func exists(_ url: URL) -> Bool {
    FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
  }

  private func listed(_ slot: AccountSlot) throws {
    try registry.save(AccountList(accounts: [AccountRecord(userId: "@bob:b", slot: slot)]))
  }

  @Test
  func aLeftoverExtraSlotIsRemovedWithItsIndexAndOutgoingFiles() async throws {
    defer { cleanUp() }
    let slot = AccountSlot.fresh()
    try writeStore(slot)
    let outgoing = OutgoingFiles.directory(for: slot.id)
    defer { try? FileManager.default.removeItem(at: outgoing) }
    try FileManager.default.createDirectory(at: outgoing, withIntermediateDirectories: true)
    try registry.save(AccountList())

    await sweep().run()

    #expect(!exists(registry.storeDirectory(for: slot)))
    #expect(!exists(outgoing))
    #expect(exists(registry.storeDirectory(for: slot).deletingLastPathComponent()))
  }

  @Test
  func theFirstSlotIsRemovedWhileOtherAccountsStaySignedIn() async throws {
    defer { cleanUp() }
    try writeStore(.legacy)
    try writeStore(first)
    try listed(first)

    await sweep().run()

    #expect(!exists(registry.storeDirectory(for: .legacy)))
    #expect(exists(data(first)))
  }

  @Test(arguments: [AccountSlot.legacy, AccountSlot.fresh()])
  func aListedSlotKeepsItsStoreEvenWithoutASession(slot: AccountSlot) async throws {
    defer { cleanUp() }
    try writeStore(slot)
    try listed(slot)

    await sweep().run()

    #expect(exists(data(slot)))
  }

  @Test(arguments: [true, false])
  func aMissingOrDamagedListKeepsEveryStore(isDamaged: Bool) async throws {
    defer { cleanUp() }
    try writeStore(.legacy)
    try writeStore(first)
    if isDamaged {
      try FileManager.default.createDirectory(
        at: registry.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data("{".utf8).write(to: registry.fileURL)
    }

    await sweep().run()

    #expect(exists(data(.legacy)))
    #expect(exists(data(first)))
  }

  @Test
  func aKeychainThatCannotBeReadKeepsTheStore() async throws {
    defer { cleanUp() }
    try writeStore(first)
    try registry.save(AccountList())

    await sweep(items: UnreadableKeychainItems()).run()

    #expect(exists(data(first)))
  }

  @Test
  func aSessionWithoutAListedAccountKeepsTheStore() async throws {
    defer { cleanUp() }
    try writeStore(first)
    try registry.save(AccountList())
    try sessionStore(first, items: items).save(
      StoredSession(
        userId: "@alice:example.org", deviceId: "DEVICE",
        homeserverURL: URL(string: "https://example.org")!, accessToken: "access-token",
        refreshToken: nil))

    await sweep().run()

    #expect(exists(data(first)))
  }

  @Test
  func aFolderTheAppDidNotNameIsKept() async throws {
    defer { cleanUp() }
    try writeStore(first)
    let foreign = registry.storeDirectory(for: AccountSlot(id: "notes"))
    try FileManager.default.createDirectory(at: foreign, withIntermediateDirectories: true)
    try registry.save(AccountList())

    await sweep().run()

    #expect(!exists(registry.storeDirectory(for: first)))
    #expect(exists(foreign))
  }

  @Test
  func aSlotWithASignInUnderWayIsKept() async throws {
    defer { cleanUp() }
    try writeStore(.legacy)
    try registry.save(AccountList())
    let sweep = sweep()
    sweep.claim(.legacy)

    await sweep.run()

    #expect(exists(data(.legacy)))
  }

  @Test(arguments: [false, true])
  func aSignInThatStartsWhileTheSweepRunsIsNotOvertaken(usesSSO: Bool) async throws {
    defer { cleanUp() }
    try writeStore(first)
    try writeStore(second)
    try registry.save(AccountList())
    let events = Events()
    let removal = ThreadHold()
    let sweep = sweep(removalExecutor: removal) { directory in
      events.add("removing")
      removal.hold()
      try FileManager.default.removeItem(at: directory)
      events.add("removed")
    }
    let sweeping = Task { await sweep.run() }
    await waitUntil { removal.isHolding }

    let signingIn = MatrixAuthenticationRepository.forTests(
      storeDirectory: registry.storeDirectory(for: first),
      sessionStore: sessionStore(first, items: WatchedKeychainItems(events: events)),
      lockHolderName: "tests")
    let server = URL(string: "http://127.0.0.1:1")!
    let login = Task {
      if usesSSO {
        _ = try? await signingIn.startSSOLogin(
          homeserver: server, identityProviderId: nil,
          redirectURL: URL(string: "twake.chat://login")!)
      } else {
        _ = try? await signingIn.login(homeserver: server, username: "alice", password: "password")
      }
    }
    sweep.claim(second)
    try await Task.sleep(for: .milliseconds(200))
    removal.release()
    await sweeping.value
    await login.value

    #expect(Array(events.all.prefix(3)) == ["removing", "removed", "signing in"])
    #expect(exists(data(second)))
  }
}

private final class Events: Sendable {
  private let list = OSAllocatedUnfairLock<[String]>(initialState: [])

  var all: [String] { list.withLock { $0 } }

  func add(_ event: String) {
    list.withLock { $0.append(event) }
  }
}

private struct WatchedKeychainItems: KeychainItems {
  let events: Events

  func add(_ attributes: [String: Any]) -> OSStatus { errSecInteractionNotAllowed }

  func update(_ query: [String: Any], to attributes: [String: Any]) -> OSStatus {
    errSecInteractionNotAllowed
  }

  func copyMatching(_ query: [String: Any], into result: inout CFTypeRef?) -> OSStatus {
    events.add("signing in")
    return errSecItemNotFound
  }

  func delete(_ query: [String: Any]) -> OSStatus { errSecItemNotFound }
}

private struct UnreadableKeychainItems: KeychainItems {
  func add(_ attributes: [String: Any]) -> OSStatus { errSecInteractionNotAllowed }

  func update(_ query: [String: Any], to attributes: [String: Any]) -> OSStatus {
    errSecInteractionNotAllowed
  }

  func copyMatching(_ query: [String: Any], into result: inout CFTypeRef?) -> OSStatus {
    errSecInteractionNotAllowed
  }

  func delete(_ query: [String: Any]) -> OSStatus { errSecInteractionNotAllowed }
}
