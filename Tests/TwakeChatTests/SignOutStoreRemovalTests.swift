import AppShared
import Domain
import Foundation
import Security
import Testing
import os

@testable import MatrixData

struct SignOutStoreRemovalTests {
  private let group: String
  private let sessionStore: KeychainSessionStore
  private let storeDirectory: URL

  init() throws {
    group = try #require(
      Bundle.main.object(forInfoDictionaryKey: "KeychainAccessGroup") as? String)
    sessionStore = KeychainSessionStore(
      service: "app.twake.ios.chat.tests.sign-out-store-removal", accessGroup: group,
      items: InMemoryKeychainItems())
    storeDirectory = FileManager.default.temporaryDirectory
      .appending(
        path: "SignOutStoreRemovalTests-\(UUID().uuidString)", directoryHint: .isDirectory)
  }

  private var storeExists: Bool {
    FileManager.default.fileExists(atPath: storeDirectory.path(percentEncoded: false))
  }

  private func cleanUp() {
    try? FileManager.default.removeItem(at: storeDirectory)
  }

  private func writeStore() throws {
    let data = storeDirectory.appending(path: "data", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    try Data("x".utf8).write(to: data.appending(path: "file"))
  }

  private func signedIn(to server: FakeHomeserver) throws {
    try sessionStore.save(
      StoredSession(
        userId: "@alice:example.org", deviceId: "DEVICE", homeserverURL: server.url,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native"))
  }

  private func repository(
    lockHolderName: String = "tests", sessionStore: KeychainSessionStore? = nil,
    removal: Removal
  ) -> MatrixAuthenticationRepository {
    MatrixAuthenticationRepository.forTests(
      storeDirectory: storeDirectory, sessionStore: sessionStore ?? self.sessionStore,
      lockHolderName: lockHolderName, removeStore: { try removal.remove($0) })
  }

  @Test
  func theSignedOutClientIsReleasedBeforeTheStoreIsRemoved() async throws {
    defer { cleanUp() }
    let server = try FakeHomeserver(responses: ["/logout": (status: "200 OK", body: "{}")])
    defer { server.stop() }
    try signedIn(to: server)
    let watched = WatchedClient()
    let aliveAtRemoval = OSAllocatedUnfairLock<Bool?>(initialState: nil)
    let store = storeDirectory
    let sessionStore = sessionStore
    let repository = MatrixAuthenticationRepository.forTests(
      storeDirectory: store, sessionStore: sessionStore, lockHolderName: "tests",
      removeStore: { directory in
        let isAlive = watched.isAlive
        aliveAtRemoval.withLock { $0 = isAlive }
        try FileManager.default.removeItem(at: directory)
      },
      restoreClient: { stored in
        let client = try await ClientProxy.restore(
          session: UserSessionMapper.sdkSession(from: stored), storeDirectory: store,
          sessionStore: sessionStore, lockHolderName: "tests",
          requestTimeout: TestLimits.slowRunner)
        watched.watch(client)
        return client
      })

    try await repository.logout()

    #expect(watched.wasWatched)
    #expect(aliveAtRemoval.withLock { $0 } == false)
    #expect(!storeExists)
  }

  @Test
  func aDeleteThatFailsOnceIsTriedAgain() async throws {
    defer { cleanUp() }
    let server = try FakeHomeserver(responses: ["/logout": (status: "200 OK", body: "{}")])
    defer { server.stop() }
    try signedIn(to: server)
    let removal = Removal(failures: 1)

    try await repository(removal: removal).logout()

    #expect(removal.attempts == 2)
    #expect(!storeExists)
    #expect(try sessionStore.load() == nil)
  }

  @Test(arguments: [true, false])
  func onlyARemovedStoreIsReportedAsAServerThatWasNotTold(isRemovable: Bool) async throws {
    defer { cleanUp() }
    let server = try FakeHomeserver(
      responses: [
        "/logout": (status: "400 Bad Request", body: #"{"errcode":"M_UNKNOWN","error":"rejected"}"#)
      ])
    defer { server.stop() }
    try signedIn(to: server)
    let repository = repository(removal: Removal(failures: isRemovable ? 0 : .max))

    let error = await #expect(throws: AuthenticationError.self) { try await repository.logout() }

    #expect((error == .serverNotInformed) == isRemovable)
    #expect(storeExists != isRemovable)
    #expect(try sessionStore.load() == nil)
  }

  @Test
  func aStoreThatStaysBehindIsNotACleanSignOut() async throws {
    defer { cleanUp() }
    let server = try FakeHomeserver(responses: ["/logout": (status: "200 OK", body: "{}")])
    defer { server.stop() }
    try signedIn(to: server)
    let removal = Removal(failures: .max)
    let repository = repository(removal: removal)

    await #expect(throws: AuthenticationError.self) { try await repository.logout() }

    #expect(removal.attempts == 3)
    #expect(storeExists)
    #expect(try sessionStore.load() == nil)
  }

  @Test
  func aLeftoverStoreIsRemovedAtLaunchWhenTheKeychainHasNoSession() async throws {
    defer { cleanUp() }
    try writeStore()

    let session = try await repository(lockHolderName: "app", removal: Removal()).restoreSession()

    #expect(session == nil)
    #expect(!storeExists)
  }

  @Test
  func aKeychainThatCannotBeReadKeepsTheStore() async throws {
    defer { cleanUp() }
    try writeStore()
    let removal = Removal()
    let locked = KeychainSessionStore(
      service: "app.twake.ios.chat.tests.sign-out-store-removal", accessGroup: group,
      items: LockedKeychainItems())
    let repository = repository(lockHolderName: "app", sessionStore: locked, removal: removal)

    await #expect(throws: AuthenticationError.self) { _ = try await repository.restoreSession() }

    #expect(removal.attempts == 0)
    #expect(storeExists)
  }

  @Test(arguments: ["nse", "decline"])
  func anotherProcessKeepsAStoreWithoutASession(lockHolderName: String) async throws {
    defer { cleanUp() }
    try writeStore()
    let removal = Removal()

    let session = try await repository(lockHolderName: lockHolderName, removal: removal)
      .restoreSession()

    #expect(session == nil)
    #expect(removal.attempts == 0)
    #expect(storeExists)
  }
}

private final class Removal: Sendable {
  private let failures: Int
  private let count = OSAllocatedUnfairLock(initialState: 0)

  init(failures: Int = 0) {
    self.failures = failures
  }

  var attempts: Int { count.withLock { $0 } }

  func remove(_ directory: URL) throws {
    let attempt = count.withLock {
      $0 += 1
      return $0
    }
    if attempt <= failures { throw CocoaError(.fileWriteUnknown) }
    try FileManager.default.removeItem(at: directory)
  }
}

private final class WatchedClient: @unchecked Sendable {
  private let lock = NSLock()
  private weak var client: ClientProxy?
  private var watched = false

  var isAlive: Bool { lock.withLock { client != nil } }
  var wasWatched: Bool { lock.withLock { watched } }

  func watch(_ client: ClientProxy) {
    lock.withLock {
      self.client = client
      watched = true
    }
  }
}

private struct LockedKeychainItems: KeychainItems {
  func add(_ attributes: [String: Any]) -> OSStatus { errSecInteractionNotAllowed }

  func update(_ query: [String: Any], to attributes: [String: Any]) -> OSStatus {
    errSecInteractionNotAllowed
  }

  func copyMatching(_ query: [String: Any], into result: inout CFTypeRef?) -> OSStatus {
    errSecInteractionNotAllowed
  }

  func delete(_ query: [String: Any]) -> OSStatus { errSecInteractionNotAllowed }
}
