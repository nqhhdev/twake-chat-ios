import AppShared
import Domain
import Foundation
import Room
import Security
import Testing
import os

@testable import MatrixData

struct RestoredWithoutStoreTests {
  private let group: String
  private let items = InMemoryKeychainItems()
  private let storeDirectory: URL

  init() throws {
    group = try #require(
      Bundle.main.object(forInfoDictionaryKey: "KeychainAccessGroup") as? String)
    storeDirectory = FileManager.default.temporaryDirectory.appending(
      path: "RestoredWithoutStoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
  }

  private func sessionStore(
    account: String = "session", items: (any KeychainItems)? = nil
  ) -> KeychainSessionStore {
    KeychainSessionStore(
      service: "app.twake.ios.chat.tests.restored-without-store", accessGroup: group,
      account: account, items: items ?? self.items)
  }

  private let suite = "RestoredWithoutStoreTests-\(UUID().uuidString)"

  private func cleanUp() {
    try? FileManager.default.removeItem(at: storeDirectory)
    UserDefaults().removePersistentDomain(forName: suite)
  }

  private var storeExists: Bool {
    FileManager.default.fileExists(atPath: storeDirectory.path(percentEncoded: false))
  }

  private func signIn(_ store: KeychainSessionStore, homeserver: URL) throws {
    try store.save(
      StoredSession(
        userId: "@alice:example.org", deviceId: "DEVICE", homeserverURL: homeserver,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native"))
  }

  private func repository(
    lockHolderName: String = "app", sessionStore: KeychainSessionStore,
    listedUserId: String? = nil, changes: Changes, calls: Calls
  ) -> MatrixAuthenticationRepository {
    MatrixAuthenticationRepository.forTests(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: lockHolderName,
      signsOutWithoutStore: lockHolderName == "app",
      onSessionChange: { changes.append($0) },
      preferences: UserDefaults(suiteName: suite) ?? .standard,
      listedUserId: { listedUserId },
      removeStore: { directory in
        calls.removedStore()
        try FileManager.default.removeItem(at: directory)
      },
      restoreClient: { _ in
        calls.restored()
        throw AuthenticationError.unknown
      })
  }

  @Test
  func aSessionWithoutItsStoreIsSignedOutWithoutMakingAStore() async throws {
    defer { cleanUp() }
    let server = try FakeHomeserver(responses: ["/logout": (status: "200 OK", body: "{}")])
    defer { server.stop() }
    let store = sessionStore()
    try signIn(store, homeserver: server.url)
    let changes = Changes()
    let calls = Calls()
    let repository = repository(sessionStore: store, changes: changes, calls: calls)

    async let first = repository.restoreSession()
    async let second = repository.restoreSession()
    let sessions = try await (first, second)

    #expect(sessions.0 == nil)
    #expect(sessions.1 == nil)
    #expect(
      changes.all == [
        .storeMissing(userId: "@alice:example.org"), .signedOut(userId: "@alice:example.org"),
      ])
    #expect(try store.load() == nil)
    await server.waitUntil {
      $0.contains { $0.hasPrefix("POST ") && $0.hasSuffix("/logout") }
    }
    #expect(calls.restores == 0)
    #expect(calls.removals == 0)
    #expect(!storeExists)
  }

  @Test
  func theNotificationExtensionLeavesTheSessionAndMakesNoStore() async throws {
    defer { cleanUp() }
    let store = sessionStore()
    try signIn(store, homeserver: try #require(URL(string: "https://example.org")))
    let changes = Changes()
    let calls = Calls()
    let repository = repository(
      lockHolderName: "nse", sessionStore: store, listedUserId: "@alice:example.org",
      changes: changes, calls: calls)

    #expect(try await repository.restoreSession() == nil)
    #expect(try store.load() != nil)
    #expect(changes.all.isEmpty)
    #expect(calls.restores == 0)
    #expect(!storeExists)
  }

  @Test
  func onlyTheAccountWithoutItsStoreIsSignedOut() async throws {
    defer { cleanUp() }
    let server = try FakeHomeserver(responses: ["/logout": (status: "200 OK", body: "{}")])
    defer { server.stop() }
    let missing = sessionStore()
    let other = sessionStore(account: "session.other")
    try signIn(missing, homeserver: server.url)
    try signIn(other, homeserver: server.url)

    _ = try await repository(sessionStore: missing, changes: Changes(), calls: Calls())
      .restoreSession()

    #expect(try missing.load() == nil)
    #expect(try other.load() != nil)
  }

  @Test
  func aListedAccountWithNeitherSessionNorStoreIsReported() async throws {
    defer { cleanUp() }
    let changes = Changes()
    let repository = repository(
      sessionStore: sessionStore(), listedUserId: "@alice:example.org", changes: changes,
      calls: Calls())

    #expect(try await repository.restoreSession() == nil)
    #expect(
      changes.all == [
        .storeMissing(userId: "@alice:example.org"), .signedOut(userId: "@alice:example.org"),
      ])
  }

  @Test
  func aFirstSignInIsNotTakenForARestore() async throws {
    defer { cleanUp() }
    let changes = Changes()
    let repository = repository(sessionStore: sessionStore(), changes: changes, calls: Calls())

    #expect(try await repository.restoreSession() == nil)
    #expect(changes.all.isEmpty)
  }

  @Test
  func aSignOutOfThisAppIsNeverReportedAsALostStore() async throws {
    defer { cleanUp() }
    let server = try FakeHomeserver(responses: ["/logout": (status: "200 OK", body: "{}")])
    defer { server.stop() }
    let store = sessionStore()
    try signIn(store, homeserver: server.url)
    let changes = Changes()
    let repository = repository(
      sessionStore: store, listedUserId: "@alice:example.org", changes: changes, calls: Calls())
    let data = storeDirectory.appending(path: "data", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    try Data("x".utf8).write(to: data.appending(path: "file"))

    try? await repository.logout()
    changes.clear()
    #expect(try await repository.restoreSession() == nil)

    #expect(changes.all.isEmpty)
  }

  @Test(arguments: [true, false])
  func aSignOutStoppedByACrashIsNotReportedAsALostStore(sessionWasDeleted: Bool) async throws {
    defer { cleanUp() }
    let server = try FakeHomeserver(responses: ["/logout": (status: "200 OK", body: "{}")])
    defer { server.stop() }
    let preferences = try #require(UserDefaults(suiteName: suite))
    let store = sessionStore()
    SignOutMarks(defaults: preferences, slot: store.account)
      .insert(userId: "@alice:example.org", deviceId: "DEVICE")
    if !sessionWasDeleted { try signIn(store, homeserver: server.url) }
    let changes = Changes()
    let repository = repository(
      sessionStore: store, listedUserId: "@alice:example.org", changes: changes, calls: Calls())

    #expect(try await repository.restoreSession() == nil)

    #expect(changes.all == [.signedOut(userId: "@alice:example.org")])
  }

  @Test(arguments: [true, false])
  func theSignOutOfAnotherDeviceHidesNothing(sessionIsThere: Bool) async throws {
    defer { cleanUp() }
    let server = try FakeHomeserver(responses: ["/logout": (status: "200 OK", body: "{}")])
    defer { server.stop() }
    let preferences = try #require(UserDefaults(suiteName: suite))
    let store = sessionStore()
    SignOutMarks(defaults: preferences, slot: "session.duplicate")
      .insert(userId: "@alice:example.org", deviceId: "DUPLICATE")
    if sessionIsThere { try signIn(store, homeserver: server.url) }
    let changes = Changes()
    let repository = repository(
      sessionStore: store, listedUserId: "@alice:example.org", changes: changes, calls: Calls())

    #expect(try await repository.restoreSession() == nil)

    #expect(
      changes.all == [
        .storeMissing(userId: "@alice:example.org"), .signedOut(userId: "@alice:example.org"),
      ])
  }

  @Test
  func aLeftOverSignOutStoreIsSweptUnlessInUse() throws {
    defer { cleanUp() }
    let left = storeDirectory.appending(path: ScratchStores.prefix + "left")
    let other = storeDirectory.appending(path: "other")
    let claimed = ScratchStores.claim()
    defer { ScratchStores.release(claimed) }
    let held = storeDirectory.appending(path: claimed.lastPathComponent)
    for directory in [left, other, held] {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    ScratchStores.sweep(in: storeDirectory)

    #expect(!FileManager.default.fileExists(atPath: left.path(percentEncoded: false)))
    #expect(FileManager.default.fileExists(atPath: other.path(percentEncoded: false)))
    #expect(FileManager.default.fileExists(atPath: held.path(percentEncoded: false)))
  }

  @Test
  func anOpenedStoreIsLeftOutOfBackups() async throws {
    defer { cleanUp() }
    let store = sessionStore()
    try signIn(store, homeserver: try #require(URL(string: "https://example.org")))
    let stored = try #require(try store.load())

    let client = try await ClientProxy.restore(
      session: UserSessionMapper.sdkSession(from: stored), storeDirectory: storeDirectory,
      sessionStore: store, lockHolderName: "tests", requestTimeout: TestLimits.slowRunner)

    let values = try URL(filePath: storeDirectory.path(percentEncoded: false))
      .resourceValues(forKeys: [.isExcludedFromBackupKey])
    #expect(values.isExcludedFromBackup == true)
    await client.close()
  }

  @Test
  func aLockedKeychainSignsNothingOut() async throws {
    defer { cleanUp() }
    let locked = sessionStore(items: InMemoryKeychainItems(failing: errSecInteractionNotAllowed))
    let changes = Changes()
    let repository = repository(
      sessionStore: locked, listedUserId: "@alice:example.org", changes: changes, calls: Calls())

    await #expect(throws: AuthenticationError.self) { try await repository.restoreSession() }
    #expect(changes.all.isEmpty)
  }

  @Test(arguments: [true, false])
  func aStoreThatIsThereOrCannotBeReadIsOpenedAndKept(isReadable: Bool) async throws {
    defer { cleanUp() }
    let data = storeDirectory.appending(path: "data", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    try Data("x".utf8).write(to: data.appending(path: "file"))
    let path = data.path(percentEncoded: false)
    try FileManager.default.setAttributes(
      [.posixPermissions: isReadable ? 0o700 : 0], ofItemAtPath: path)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
    }
    let store = sessionStore()
    try signIn(store, homeserver: try #require(URL(string: "https://example.org")))
    let changes = Changes()
    let calls = Calls()
    let repository = repository(sessionStore: store, changes: changes, calls: calls)

    await #expect(throws: AuthenticationError.self) { try await repository.restoreSession() }
    #expect(calls.restores == 1)
    #expect(try store.load() != nil)
    #expect(changes.all.isEmpty)
  }

  @Test
  func theCallListStaysOutOfBackupsAfterEveryRewrite() throws {
    defer { cleanUp() }
    let file = storeDirectory.appending(path: "call-history.json")
    let history = CallHistoryFileStore(fileURL: file) { BackupExclusion.exclude($0) }

    for index in 0..<2 {
      history.remember(
        CallHistoryRecord(
          id: UUID(), roomId: "!room\(index)", title: "Call", startedAt: Date(), endedAt: Date(),
          outcome: .outgoing, hasVideo: false, eventId: nil))
      let values = try URL(filePath: file.path(percentEncoded: false))
        .resourceValues(forKeys: [.isExcludedFromBackupKey])
      #expect(values.isExcludedFromBackup == true)
    }
  }
}

private final class Changes: Sendable {
  private let changes = OSAllocatedUnfairLock(initialState: [SessionChange]())

  var all: [SessionChange] { changes.withLock { $0 } }

  func append(_ change: SessionChange) {
    changes.withLock { $0.append(change) }
  }

  func clear() {
    changes.withLock { $0.removeAll() }
  }
}

private final class Calls: Sendable {
  private let counts = OSAllocatedUnfairLock(initialState: (restores: 0, removals: 0))

  var restores: Int { counts.withLock { $0.restores } }
  var removals: Int { counts.withLock { $0.removals } }

  func restored() {
    counts.withLock { $0.restores += 1 }
  }

  func removedStore() {
    counts.withLock { $0.removals += 1 }
  }
}
