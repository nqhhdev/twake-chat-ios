import AppShared
import Domain
import DomainTestSupport
import Foundation
import Testing
import os

@testable import MatrixData

/// `MatrixAuthenticationRepository` without a homeserver (TWAK-64). The session is kept in memory and the store
/// directory is temporary. The unreachable server is a closed local port, so nothing leaves the machine.
@Suite(.serialized)
struct MatrixAuthenticationRepositoryTests {
  private static let unreachable = URL(string: "http://127.0.0.1:9")!
  private let sessionStore: KeychainSessionStore
  private let storeDirectory: URL

  init() throws {
    let group = try #require(
      Bundle.main.object(forInfoDictionaryKey: "KeychainAccessGroup") as? String)
    sessionStore = KeychainSessionStore(
      service: "app.twake.ios.chat.tests.matrix-authentication-repository", accessGroup: group,
      items: InMemoryKeychainItems())
    try sessionStore.delete()
    storeDirectory = FileManager.default.temporaryDirectory
      .appending(
        path: "MatrixAuthenticationRepositoryTests-\(UUID().uuidString)",
        directoryHint: .isDirectory)
  }

  private func repository() -> MatrixAuthenticationRepository {
    MatrixAuthenticationRepository.forTests(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: "tests")
  }

  private func pendingFiles(in account: URL) throws -> [URL] {
    let folder = try OutgoingFiles.newFolder(in: account)
    return try ["photo.jpg", "sealed-1"].map { name in
      let file = folder.appending(path: name)
      try Data("x".utf8).write(to: file)
      return file
    }
  }

  private func exists(_ file: URL) -> Bool {
    FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
  }

  @Test(arguments: ["@bob:example.org", "@alice:example.org"])
  func signingOutDeletesThisAccountsPendingFilesAndNoOtherAccounts(userId: String) async throws {
    defer { cleanUp() }
    let scratch = FileManager.default.temporaryDirectory.appending(path: "pending-\(UUID())")
    defer { try? FileManager.default.removeItem(at: scratch) }
    let leaving = scratch.appending(path: "leaving", directoryHint: .isDirectory)
    let removed = try pendingFiles(in: leaving)
    let kept = try pendingFiles(in: scratch.appending(path: "staying", directoryHint: .isDirectory))
    let saved = savedSession()
    try sessionStore.save(
      StoredSession(
        userId: userId, deviceId: saved.deviceId, homeserverURL: saved.homeserverURL,
        accessToken: saved.accessToken, refreshToken: saved.refreshToken,
        slidingSyncVersion: saved.slidingSyncVersion))
    let repository = MatrixAuthenticationRepository.forTests(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: "tests",
      temporaryFiles: TemporaryFiles(root: storeDirectory.appending(path: "tmp")),
      outgoingDirectory: leaving)

    try? await repository.logout()

    for file in removed { #expect(!exists(file)) }
    for file in kept { #expect(exists(file)) }
  }

  private func savedSession(slidingSyncVersion: String? = "native") -> StoredSession {
    StoredSession(
      userId: "@alice:example.org", deviceId: "DEVICE", homeserverURL: Self.unreachable,
      accessToken: "access-token", refreshToken: "refresh-token",
      slidingSyncVersion: slidingSyncVersion)
  }

  private func cleanUp() {
    try? sessionStore.delete()
    try? FileManager.default.removeItem(at: storeDirectory)
  }

  private var storeDirectoryExists: Bool {
    FileManager.default.fileExists(atPath: storeDirectory.path(percentEncoded: false))
  }

  @Test func restoreWithNothingSavedReturnsNilAndNoClient() async throws {
    defer { cleanUp() }
    let repository = repository()
    #expect(try await repository.restoreSession() == nil)
    #expect(await repository.clientProxy == nil)
  }

  /// The Keychain keeps the sliding sync version the repository saves, so a restore can use it.
  @Test(arguments: ["native", "none"])
  func keychainKeepsTheSlidingSyncVersion(version: String) throws {
    defer { cleanUp() }
    let saved = savedSession(slidingSyncVersion: version)
    try sessionStore.save(saved)
    #expect(try sessionStore.load()?.slidingSyncVersion == version)
  }

  /// Logout after a cold launch (no client yet) whose server cannot be reached: it reports `serverUnreachable` and
  /// still clears the store and the Keychain item.
  @Test
  func logoutWithoutAClientAndNoServerStillDeletesTheStoreAndTheKeychainItem() async throws {
    defer { cleanUp() }
    try FileManager.default.createDirectory(
      at: storeDirectory.appending(path: "data"), withIntermediateDirectories: true)
    try Data("x".utf8).write(to: storeDirectory.appending(path: "data/file"))
    try sessionStore.save(savedSession())

    await #expect(throws: AuthenticationError.serverNotInformed) {
      try await repository().logout()
    }

    #expect(!storeDirectoryExists)
    #expect(try sessionStore.load() == nil)
  }

  /// The SDK store holds one session: a sign-in while one is saved is refused before any network call, and the saved
  /// session and the store are left alone.
  @Test
  func logoutDeletesThatAccountsDecryptedFilesOnly() async throws {
    let root = FileManager.default.temporaryDirectory.appending(
      path: "logout-decrypted-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer {
      cleanUp()
      try? FileManager.default.removeItem(at: root)
    }
    let files = TemporaryFiles(root: root)
    let secret = try files.file(slot: "@alice:example.org", name: "secret.bin")
    try Data("secret".utf8).write(to: secret)
    let other = try files.file(slot: "@bob:example.org", name: "other.bin")
    try Data("other".utf8).write(to: other)
    try sessionStore.save(savedSession())
    let repository = MatrixAuthenticationRepository.forTests(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: "tests",
      temporaryFiles: files)
    await #expect(throws: AuthenticationError.serverNotInformed) {
      try await repository.logout()
    }
    #expect(!FileManager.default.fileExists(atPath: secret.path(percentEncoded: false)))
    #expect(FileManager.default.fileExists(atPath: other.path(percentEncoded: false)))
  }

  @Test func loginWhileASessionIsSavedIsRefusedAndKeepsIt() async throws {
    defer { cleanUp() }
    let saved = savedSession()
    try sessionStore.save(saved)
    try FileManager.default.createDirectory(at: storeDirectory, withIntermediateDirectories: true)
    let repository = repository()

    await #expect(throws: AuthenticationError.unknown) {
      _ = try await repository.login(
        homeserver: Self.unreachable, username: "bob", password: "password")
    }

    #expect(try sessionStore.load() == saved)
    #expect(storeDirectoryExists)
    #expect(await repository.clientProxy == nil)
  }

  @Test func logoutWithNothingToDeleteDoesNotThrow() async throws {
    defer { cleanUp() }
    try await repository().logout()
    #expect(!storeDirectoryExists)
  }

  /// A server that cannot be reached is reported as `serverUnreachable`, nothing is saved and no client is kept.
  @Test
  func loginToAnUnreachableServerReportsServerUnreachable() async throws {
    defer { cleanUp() }
    let repository = repository()
    let thrown = await #expect(throws: AuthenticationError.self) {
      try await repository.login(
        homeserver: Self.unreachable, username: "alice", password: "password")
    }
    #expect(thrown == .serverUnreachable || thrown == .network)
    #expect(try sessionStore.load() == nil)
    #expect(await repository.clientProxy == nil)
  }

  /// A restore that fails because the server cannot be reached reports `serverUnreachable` and must not lose the
  /// saved session: the next launch can try again.
  @Test
  func aRestoreThatCannotReachTheServerReportsItAndKeepsTheSavedSession() async throws {
    defer { cleanUp() }
    let saved = savedSession()
    try sessionStore.save(saved)
    let repository = repository()
    let restored = try await repository.restoreSession()
    #expect(restored?.userId == saved.userId)
    #expect(await repository.clientProxy != nil)
    #expect(try sessionStore.load() == saved)
  }

  /// Restore against a local fake homeserver: a fresh client on the saved session reports its user and device.
  @Test
  func restoreBuildsAClientForTheSavedSession() async throws {
    defer { cleanUp() }
    let server = try FakeHomeserver()
    defer { server.stop() }
    let homeserver = server.url
    let saved = StoredSession(
      userId: "@alice:example.org", deviceId: "DEVICE", homeserverURL: homeserver,
      accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native")
    try sessionStore.save(saved)
    let repository = repository()

    let restored = try #require(try await repository.restoreSession())

    #expect(restored.userId == saved.userId)
    #expect(restored.deviceId == saved.deviceId)
    let proxy = try #require(await repository.clientProxy)
    #expect(try proxy.userId == saved.userId)
    #expect(try proxy.deviceId == saved.deviceId)
  }

  /// Logout whose server call fails: the store directory and the Keychain item are still deleted, and the failure is
  /// reported afterwards (card TWAK-64, ADR 0007). The fake homeserver answers `/versions` and rejects `/logout`.
  @Test
  func logoutWhenTheServerCallFailsStillDeletesLocallyAndReportsTheError() async throws {
    defer { cleanUp() }
    let server = try FakeHomeserver()
    defer { server.stop() }
    let homeserver = server.url
    try sessionStore.save(
      StoredSession(
        userId: "@alice:example.org", deviceId: "DEVICE", homeserverURL: homeserver,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native"))
    let repository = repository()
    _ = try #require(try await repository.restoreSession())
    #expect(storeDirectoryExists)

    await #expect(throws: AuthenticationError.serverNotInformed) {
      try await repository.logout()
    }

    #expect(server.requests.contains { $0.hasPrefix("POST ") && $0.hasSuffix("/logout") })
    #expect(!storeDirectoryExists)
    #expect(try sessionStore.load() == nil)
    #expect(await repository.clientProxy == nil)
  }
  /// Logout after a cold launch, with a saved session and no client yet: a client is restored first, so the server is
  /// still asked to sign the device out (`POST …/logout`), and the local state is deleted.
  @Test
  func logoutAfterAColdLaunchStillCallsTheServer() async throws {
    defer { cleanUp() }
    let server = try FakeHomeserver()
    defer { server.stop() }
    try sessionStore.save(
      StoredSession(
        userId: "@alice:example.org", deviceId: "DEVICE", homeserverURL: server.url,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native"))

    await #expect(throws: AuthenticationError.serverNotInformed) {
      try await repository().logout()
    }

    #expect(server.requests.contains { $0.hasPrefix("POST ") && $0.hasSuffix("/logout") })
    #expect(!storeDirectoryExists)
    #expect(try sessionStore.load() == nil)
  }

  // MARK: Tester (TWAK-64): login, and logout whose server call succeeds, against the local fake homeserver.

  private static let loginAnswer = (
    status: "200 OK",
    body: """
    {"user_id":"@alice:example.org","access_token":"fixture-access","device_id":"NEWDEVICE",\
    "refresh_token":"fixture-refresh"}
    """
  )
  private static let logoutAnswer = (status: "200 OK", body: "{}")

  @Test(arguments: [true, false])
  func aPusherThatCannotBeRemovedDoesNotHoldTheSignOut(isSilent: Bool) async throws {
    defer { cleanUp() }
    let server = try FakeHomeserver(responses: ["/pushers/set": (status: "200 OK", body: "{}")])
    defer { server.stop() }
    try sessionStore.save(
      StoredSession(
        userId: "@alice:example.org", deviceId: "DEVICE", homeserverURL: server.url,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native"))
    let repository = repository()
    _ = try #require(try await repository.restoreSession())
    let sets = { @Sendable (requests: [String]) in
      requests.filter { $0.hasSuffix("/pushers/set") }.count
    }
    let clock = SteppingClock {
      if isSilent { await server.waitUntil { sets($0) == 2 } }
    }
    let pusher = PusherProxy(
      authentication: repository, gatewayURL: "https://push.example.org/notify",
      deviceName: "Twake Chat on iPhone", clock: isSilent ? clock : ContinuousClock(),
      removalLimit: isSilent ? PusherProxy.removalLimit : TestLimits.slowRunner)
    try await pusher.register(deviceToken: Data([1, 2, 3]), isProduction: false)
    if isSilent {
      server.leaveUnanswered(pathEndingWith: "/pushers/set")
    } else {
      server.answer(pathEndingWith: "/pushers/set", with: "{}", status: "500 Internal Server Error")
    }

    await pusher.unregister()
    await pusher.unregister()

    #expect(sets(server.requests) == 2)
    let removal = try #require(server.lastBody(ofPathEndingWith: "/pushers/set"))
    #expect(removal["kind"] is NSNull)
    #expect(removal["app_id"] as? String == "app.twake.ios.chat.sandbox")
    if isSilent {
      let step = PusherProxy.removalLimit / ServerAnswer.steps
      #expect(clock.sleeps == Array(repeating: step, count: ServerAnswer.steps))
    }
  }

  @Test func onlyTheTestRepositoryBoundsItsClientsRequests() {
    defer { cleanUp() }
    let app = MatrixAuthenticationRepository(
      storeDirectory: storeDirectory, sessionStore: sessionStore)

    #expect(app.requestTimeout == nil)
    #expect(app.syncStopLimit == .seconds(5))
    #expect(app.roomSnapshotLimit == .seconds(3))
    #expect(repository().requestTimeout == TestLimits.slowRunner)
    #expect(repository().syncStopLimit == TestLimits.slowRunner)
    #expect(repository().roomSnapshotLimit == TestLimits.slowRunner)
  }

  @Test
  func aLogoutAnsweredAfterTheAppsLimitSucceedsWithTheTestLimits() async throws {
    defer { cleanUp() }
    let server = try FakeHomeserver()
    defer { server.stop() }
    server.leaveUnanswered(pathEndingWith: "/logout")
    try sessionStore.save(
      StoredSession(
        userId: "@alice:example.org", deviceId: "DEVICE", homeserverURL: server.url,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native"))
    let clock = LateAnswerClock(after: ClientProxy.logoutAnswerLimit + .seconds(1)) {
      await server.waitUntil { $0.contains { $0.hasSuffix("/logout") } }
      server.answer(pathEndingWith: "/logout", with: "{}")
    }
    let repository = MatrixAuthenticationRepository.forTests(
      storeDirectory: storeDirectory, sessionStore: sessionStore, retireClock: clock)

    try await repository.logout()

    #expect(clock.hasAnswered)
    #expect(try sessionStore.load() == nil)
  }

  @Test(arguments: [true, false])
  func aLogoutWithoutAnAnswerEndsAndItsLateAnswerLeavesTheNextSignInAlone(
    isSilent: Bool
  ) async throws {
    defer { cleanUp() }
    let server = try FakeHomeserver(responses: [
      "/login": Self.loginAnswer,
      "/logout": (status: "500 Internal Server Error", body: "{}"),
    ])
    defer { server.stop() }
    if isSilent { server.leaveUnanswered(pathEndingWith: "/logout") }
    try sessionStore.save(
      StoredSession(
        userId: "@alice:example.org", deviceId: "DEVICE", homeserverURL: server.url,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native"))
    let changes = OSAllocatedUnfairLock<[SessionChange]>(initialState: [])
    let clock = SteppingClock {
      await server.waitUntil { $0.contains { $0.hasSuffix("/logout") } }
    }
    let repository = MatrixAuthenticationRepository(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: "tests",
      onSessionChange: { change in changes.withLock { $0.append(change) } },
      retireClock: clock, requestTimeout: TestLimits.slowRunner, restoreClient: nil)

    await #expect(throws: AuthenticationError.serverNotInformed) {
      try await repository.logout(stopLimit: TestLimits.slowRunner, delayingStop: {})
    }

    let step = ClientProxy.logoutAnswerLimit / ServerAnswer.steps
    #expect(clock.sleeps == Array(repeating: step, count: ServerAnswer.steps))
    #expect(!storeDirectoryExists)
    #expect(try sessionStore.load() == nil)
    _ = try await repository.login(homeserver: server.url, username: "alice", password: "password")
    let signedIn = try #require(try sessionStore.load())
    let logouts = server.requests.filter { $0.hasSuffix("/logout") }.count

    server.answer(pathEndingWith: "/logout", with: "{}")
    if !isSilent {
      await server.waitUntil { $0.filter { $0.hasSuffix("/logout") }.count > logouts }
    }

    #expect(try sessionStore.load() == signedIn)
    #expect(storeDirectoryExists)
    #expect(await repository.clientProxy != nil)
    #expect(
      changes.withLock { $0 } == [
        .signedOut(userId: "@alice:example.org"), .signedIn(userId: "@alice:example.org"),
      ])
  }

  /// Card: a plain username and a full `@user:server` are both sent to the server unchanged as the user identifier
  /// (login.dart), and login returns and saves the session, sliding sync version included, and keeps the client.
  @Test
  func signInAndSignOutAreReportedForTheAccountRegistry() async throws {
    defer { cleanUp() }
    let server = try FakeHomeserver(responses: ["/login": Self.loginAnswer])
    defer { server.stop() }
    let changes = SessionChanges()
    let repository = MatrixAuthenticationRepository.forTests(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: "tests",
      onSessionChange: { changes.append($0) })

    _ = try await repository.login(
      homeserver: server.url, username: "alice", password: "fixture-password")
    #expect(changes.all == [.signedIn(userId: "@alice:example.org")])

    try? await repository.logout()
    #expect(
      changes.all == [
        .signedIn(userId: "@alice:example.org"), .signedOut(userId: "@alice:example.org"),
      ])
  }

  @Test
  func aSignOutWithNothingSavedReportsNothing() async throws {
    defer { cleanUp() }
    let changes = SessionChanges()
    let repository = MatrixAuthenticationRepository.forTests(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: "tests",
      onSessionChange: { changes.append($0) })
    try await repository.logout()
    #expect(changes.all.isEmpty)
  }

  @Test(arguments: ["alice", "@alice:example.org"])
  func loginSendsTheUsernameUnchangedAndSavesTheSession(username: String) async throws {
    defer { cleanUp() }
    let server = try FakeHomeserver(responses: ["/login": Self.loginAnswer])
    defer { server.stop() }
    let repository = repository()

    let session = try await repository.login(
      homeserver: server.url, username: username, password: "fixture-password")

    let body = try #require(server.lastBody(ofPathEndingWith: "/login"))
    #expect(body["type"] as? String == "m.login.password")
    let identifier = try #require(body["identifier"] as? [String: Any])
    #expect(identifier["type"] as? String == "m.id.user")
    #expect(identifier["user"] as? String == username)

    #expect(session.userId == "@alice:example.org")
    #expect(session.deviceId == "NEWDEVICE")
    #expect(session.accessToken == "fixture-access")
    #expect(session.refreshToken == "fixture-refresh")
    #expect(session.homeserverURL.host() == server.url.host())
    #expect(session.homeserverURL.port == server.url.port)

    let saved = try #require(try sessionStore.load())
    #expect(saved.userId == session.userId)
    #expect(saved.deviceId == session.deviceId)
    #expect(saved.accessToken == session.accessToken)
    #expect(saved.refreshToken == session.refreshToken)
    #expect(saved.homeserverURL == session.homeserverURL)
    #expect(saved.slidingSyncVersion == "native")
    #expect(storeDirectoryExists)
    let proxy = try #require(await repository.clientProxy)
    #expect(try proxy.userId == "@alice:example.org")
    #expect(try proxy.deviceId == "NEWDEVICE")
  }

  /// The server rejects the password (`403 M_FORBIDDEN`): `invalidCredentials`, nothing saved, no client kept.
  @Test
  func loginRejectedByTheServerReportsInvalidCredentialsAndSavesNothing() async throws {
    defer { cleanUp() }
    let server = try FakeHomeserver(responses: [
      "/login": (
        status: "403 Forbidden",
        body: #"{"errcode":"M_FORBIDDEN","error":"Invalid username or password"}"#
      )
    ])
    defer { server.stop() }
    let repository = repository()

    await #expect(throws: AuthenticationError.invalidCredentials) {
      _ = try await repository.login(
        homeserver: server.url, username: "alice", password: "wrong-password")
    }

    #expect(server.requests.contains { $0.hasPrefix("POST ") && $0.hasSuffix("/login") })
    #expect(try sessionStore.load() == nil)
    #expect(await repository.clientProxy == nil)
  }

  /// The integration test's flow, offline: log in, restore the saved session in a fresh repository on the same store,
  /// then log out with a server that accepts it. Logout reports no error and deletes the store and the Keychain item.
  @Test
  func loginThenRestoreInAFreshClientThenLogoutClearsEverything() async throws {
    defer { cleanUp() }
    let server = try FakeHomeserver(responses: [
      "/login": Self.loginAnswer, "/logout": Self.logoutAnswer,
    ])
    defer { server.stop() }

    let session = try await repository().login(
      homeserver: server.url, username: "alice", password: "fixture-password")

    let restoring = MatrixAuthenticationRepository.forTests(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: "tests-restore")
    let restored = try #require(try await restoring.restoreSession())
    #expect(restored == session)
    let proxy = try #require(await restoring.clientProxy)
    #expect(try proxy.userId == session.userId)
    #expect(try proxy.deviceId == session.deviceId)

    try await restoring.logout()

    #expect(server.requests.contains { $0.hasPrefix("POST ") && $0.hasSuffix("/logout") })
    #expect(!storeDirectoryExists)
    #expect(try sessionStore.load() == nil)
    #expect(await restoring.clientProxy == nil)
    #expect(try await restoring.restoreSession() == nil)
  }

  @Test
  func twoRestoresShareOneClientAndAFailedRestoreCanBeRetried() async throws {
    defer { cleanUp() }
    let server = try FakeHomeserver()
    defer { server.stop() }
    try sessionStore.save(
      StoredSession(
        userId: "@alice:example.org", deviceId: "DEVICE", homeserverURL: server.url,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native"))
    let factory = RestoreFactory(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: "tests")
    let repository = MatrixAuthenticationRepository.forTests(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: "tests",
      restoreClient: { stored in try await factory.restore(stored) })

    factory.failNext = true
    await #expect(throws: AuthenticationError.self) {
      try await repository.restoreSession()
    }
    #expect(await repository.clientProxy == nil)
    #expect(factory.calls == 1)

    async let first = repository.restoreSession()
    async let second = repository.restoreSession()
    let restored = try await (first, second)
    #expect(restored.0?.userId == "@alice:example.org")
    #expect(restored.1?.userId == "@alice:example.org")
    #expect(factory.calls == 2)
    let proxy = try #require(await repository.clientProxy)

    _ = try await repository.restoreSession()
    #expect(factory.calls == 2)
    #expect(await repository.clientProxy === proxy)
  }

  @Test func twoPushesAtOnceForOneSlotUseOneClient() async throws {
    defer { cleanUp() }
    let server = try FakeHomeserver()
    defer { server.stop() }
    try sessionStore.save(
      StoredSession(
        userId: "@alice:example.org", deviceId: "DEVICE", homeserverURL: server.url,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native"))
    let data = storeDirectory.appending(path: "data", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    try Data("x".utf8).write(to: data.appending(path: "file"))
    let factory = RestoreFactory(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: "nse")
    let repositories = NotificationRepositories()
    let push: @Sendable () async throws -> MatrixAuthenticationRepository = {
      [storeDirectory, sessionStore] in
      let repository = repositories.repository(for: "slot") {
        MatrixAuthenticationRepository.forTests(
          storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: "nse",
          restoreClient: { stored in try await factory.restore(stored) })
      }
      _ = try await repository.restoreSession()
      return repository
    }

    async let first = push()
    async let second = push()
    let used = try await (first, second)

    let next = try await push()

    #expect(used.0 === used.1)
    #expect(next === used.0)
    #expect(factory.calls == 1)
  }

  @Test(.timeLimit(.minutes(1)))
  func aRestoreInTheAppDoesNotWaitForTheSlidingSyncDiscovery() async throws {
    defer { cleanUp() }
    let server = try FakeHomeserver()
    defer { server.stop() }
    try sessionStore.save(
      StoredSession(
        userId: "@alice:example.org", deviceId: "DEVICE", homeserverURL: server.url,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "none"))
    let factory = RestoreFactory(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: "app")
    let (asked, continuation) = AsyncStream<URL>.makeStream()
    let repository = MatrixAuthenticationRepository.forTests(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: "app",
      applyMediaPolicy: { _, _ in },
      serverVersions: { url in
        continuation.yield(url)
        try? await Task.sleep(for: .seconds(3600))
        return nil
      },
      restoreClient: { stored in try await factory.restore(stored) })

    let restored = try await repository.restoreSession()

    #expect(restored?.userId == "@alice:example.org")
    var urls = asked.makeAsyncIterator()
    let url = await urls.next()
    #expect(url?.path == "/_matrix/client/versions")
  }

  @Test(.timeLimit(.minutes(5)))
  func twoConcurrentRestoresKeepSyncStatesAndEnableQueuesOnce() async throws {
    defer { cleanUp() }
    let server = try FakeHomeserver(responses: [
      "/sync": (status: "200 OK", body: #"{"pos":"0","lists":{},"rooms":{},"extensions":{}}"#)
    ])
    defer { server.stop() }
    try sessionStore.save(
      StoredSession(
        userId: "@alice:example.org", deviceId: "DEVICE", homeserverURL: server.url,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native"))
    let factory = RestoreFactory(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: "tests")
    let repository = MatrixAuthenticationRepository.forTests(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: "tests",
      restoreClient: { stored in try await factory.restore(stored) })
    var states = repository.syncStates.states().makeAsyncIterator()

    async let first = repository.restoreSession()
    async let second = repository.restoreSession()
    _ = try await (first, second)
    let proxy = try #require(await repository.clientProxy)
    _ = try await proxy.startSync()
    _ = try #require(await states.next())

    #expect(await repository.sendQueueEnableCount == 1)
    try? await repository.logout()
  }

  @Test func theAppSetsTheRetentionPolicyOncePerClientAndSignOutForgetsTheChoice() async throws {
    defer { cleanUp() }
    let server = try FakeHomeserver()
    defer { server.stop() }
    let suite = "media-retention-\(UUID().uuidString)"
    let preferences = try #require(UserDefaults(suiteName: suite))
    defer { preferences.removePersistentDomain(forName: suite) }
    try sessionStore.save(
      StoredSession(
        userId: "@alice:example.org", deviceId: "DEVICE", homeserverURL: server.url,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native"))
    let factory = RestoreFactory(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: "app")
    let applied = AppliedPolicies()
    let repository = MatrixAuthenticationRepository.forTests(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: "app",
      preferences: try #require(UserDefaults(suiteName: suite)),
      applyMediaPolicy: { _, policy in applied.append(policy.lastAccessExpiry) },
      restoreClient: { stored in try await factory.restore(stored) })

    async let first = repository.restoreSession()
    async let second = repository.restoreSession()
    _ = try await (first, second)
    _ = try await repository.restoreSession()
    #expect(applied.all == [2_592_000])

    try await repository.setMediaRetention(.week)
    #expect(applied.all == [2_592_000, 604_800])
    #expect(await repository.mediaRetention() == .week)

    try? await repository.logout()
    let settings = MediaRetentionSettings(defaults: preferences)
    #expect(settings.retention(for: "@alice:example.org") == .month)
  }

  @Test func aProcessOtherThanTheAppSetsNoRetentionPolicy() async throws {
    defer { cleanUp() }
    let server = try FakeHomeserver()
    defer { server.stop() }
    try sessionStore.save(
      StoredSession(
        userId: "@alice:example.org", deviceId: "DEVICE", homeserverURL: server.url,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native"))
    let data = storeDirectory.appending(path: "data", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    try Data("x".utf8).write(to: data.appending(path: "file"))
    let factory = RestoreFactory(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: "nse")
    let applied = AppliedPolicies()
    let repository = MatrixAuthenticationRepository.forTests(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: "nse",
      applyMediaPolicy: { _, policy in applied.append(policy.lastAccessExpiry) },
      restoreClient: { stored in try await factory.restore(stored) })

    _ = try await repository.restoreSession()

    #expect(applied.all.isEmpty)
  }
}

struct FakeHomeserverOrderTests {
  @Test func aRequestReadLateStillCountsFromWhenItsConnectionOpened() async throws {
    let server = try FakeHomeserver()
    defer { server.stop() }
    let early = try connection(to: server)
    let logout = try connection(to: server)
    defer {
      close(early)
      close(logout)
    }

    post("/logout", on: logout)
    await server.waitUntil { $0.count == 1 }
    post("/sync", on: early)
    await server.waitUntil { $0.count == 2 }
    #expect(server.connectedAfterLast(endingWith: "/logout") == [])

    let next = try connection(to: server)
    defer { close(next) }
    post("/sync", on: next)
    await server.waitUntil { $0.count == 3 }
    #expect(server.connectedAfterLast(endingWith: "/logout") == ["POST /sync"])
  }

  private func connection(to server: FakeHomeserver) throws -> Int32 {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = UInt16(try #require(server.url.port)).bigEndian
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let connected = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
      }
    }
    try #require(connected)
    return fd
  }

  private func post(_ path: String, on fd: Int32) {
    let request = "POST \(path) HTTP/1.1\r\nContent-Length: 0\r\n\r\n"
    _ = Data(request.utf8).withUnsafeBytes { write(fd, $0.baseAddress, request.utf8.count) }
  }
}

/// A homeserver on the loopback interface for the tests above: `GET …/versions` advertises native sliding sync,
/// `…/logout` fails with `400 M_UNKNOWN`, anything else is `404 M_UNRECOGNIZED`. `responses` replaces the answer for
/// a path suffix (for example `/login`), or for one method of it (`PUT /login`). It records each request line and body.
/// Plain BSD sockets (re-exported by Foundation), one thread per connection; nothing leaves the machine.
/// Internal, not private: the TWAK-65 root lifecycle tests reuse it.
final class FakeHomeserver: @unchecked Sendable {
  let url: URL
  private let listening: Int32
  private var responses: [String: (status: String, body: String)]
  private let lock = NSLock()
  private var recorded: [String] = []
  private var connections: [Int] = []
  private var recordedBodies: [(request: String, body: String)] = []
  private var stopped = false
  private var held: [(client: Int32, pos: String)] = []
  private var silentPaths: [String] = []
  private var unanswered: [(client: Int32, path: String)] = []

  var requests: [String] { lock.withLock { recorded } }

  func connectedAfterLast(endingWith suffix: String) -> [String]? {
    let all = lock.withLock { Array(zip(connections, recorded)) }
    guard let last = all.filter({ $0.1.hasSuffix(suffix) }).map(\.0).max() else { return nil }
    return all.filter { $0.0 > last }.map(\.1)
  }

  func waitUntil(
    sourceLocation: SourceLocation = #_sourceLocation, _ predicate: @Sendable ([String]) -> Bool
  ) async {
    await DomainTestSupport.waitUntil(sourceLocation: sourceLocation) { predicate(requests) }
  }

  /// The JSON body of the last request whose path ends with `suffix`.
  func lastBody(ofPathEndingWith suffix: String) -> [String: Any]? {
    body { $0.hasSuffix(suffix) }
  }

  func body(containing fragment: String) -> [String: Any]? {
    body { $0.contains(fragment) }
  }

  private func body(matching predicate: (String) -> Bool) -> [String: Any]? {
    let body = lock.withLock { recordedBodies.last { predicate($0.request) }?.body }
    return body.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
  }

  func bodies(ofPathEndingWith suffix: String) -> [[String: Any]] {
    let bodies = lock.withLock { recordedBodies.filter { $0.request.hasSuffix(suffix) } }
    return bodies.compactMap {
      try? JSONSerialization.jsonObject(with: Data($0.body.utf8)) as? [String: Any]
    }
  }

  init(responses: [String: (status: String, body: String)] = [:]) throws {
    self.responses = responses
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = 0
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let bound = withUnsafeMutablePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(fd, $0, length) == 0 && listen(fd, 16) == 0 && getsockname(fd, $0, &length) == 0
      }
    }
    guard bound else {
      close(fd)
      throw POSIXError(.EADDRNOTAVAIL)
    }
    listening = fd
    url = URL(string: "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))")!
    Thread.detachNewThread { [self] in acceptLoop() }
  }

  func stop() {
    let waiting = lock.withLock {
      stopped = true
      defer {
        held = []
        unanswered = []
      }
      return held.map(\.client) + unanswered.map(\.client)
    }
    for client in waiting { close(client) }
  }

  func leaveUnanswered(pathEndingWith suffix: String) {
    lock.withLock { silentPaths.append(suffix) }
  }

  private func isLeftUnanswered(_ client: Int32, asking target: String) -> Bool {
    let path = URLComponents(string: target)?.path ?? ""
    return lock.withLock {
      guard !stopped, silentPaths.contains(where: { path.hasSuffix($0) }) else { return false }
      unanswered.append((client, path))
      return true
    }
  }

  func answer(pathEndingWith suffix: String, with body: String, status: String = "200 OK") {
    let waiting = lock.withLock {
      silentPaths.removeAll { $0 == suffix }
      let waiting = unanswered.filter { $0.path.hasSuffix(suffix) }
      unanswered.removeAll { $0.path.hasSuffix(suffix) }
      return waiting
    }
    for waiter in waiting { send(Self.response("200 OK", body), to: waiter.client) }
    let position = Self.position(of: body)
    let released = lock.withLock {
      responses[suffix] = (status: status, body: body)
      guard suffix == "/sync" else { return [(client: Int32, pos: String)]() }
      let released = held.filter { $0.pos != position }
      held.removeAll { $0.pos != position }
      return released
    }
    for waiter in released { send(Self.response("200 OK", body), to: waiter.client) }
  }

  private static func position(of body: String) -> String? {
    let object = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any]
    return object?["pos"] as? String
  }

  private func hold(_ client: Int32, askingAfter target: String) -> Bool {
    guard let url = URLComponents(string: target), url.path.hasSuffix("/sync") else { return false }
    guard let pos = url.queryItems?.first(where: { $0.name == "pos" })?.value else { return false }
    return lock.withLock {
      guard !stopped, let current = responses["/sync"], Self.position(of: current.body) == pos
      else { return false }
      held.append((client, pos))
      return true
    }
  }

  private func send(_ response: String, to client: Int32) {
    _ = Data(response.utf8).withUnsafeBytes { write(client, $0.baseAddress, response.utf8.count) }
    close(client)
  }

  private var isStopped: Bool { lock.withLock { stopped } }

  private func acceptLoop() {
    defer { close(listening) }
    var connection = 0
    while !isStopped {
      var waiting = pollfd(fd: listening, events: Int16(POLLIN), revents: 0)
      guard poll(&waiting, 1, 100) > 0 else { continue }
      let client = accept(listening, nil, nil)
      guard client >= 0 else { continue }
      var on: Int32 = 1
      setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
      connection += 1
      Thread.detachNewThread { [self, connection] in serve(client, connection: connection) }
    }
  }

  private func serve(_ client: Int32, connection: Int) {
    var buffer = Data()
    var chunk = [UInt8](repeating: 0, count: 65_536)
    while true {
      let count = read(client, &chunk, chunk.count)
      guard count > 0 else {
        close(client)
        return
      }
      buffer.append(contentsOf: chunk[0..<count])
      guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else { continue }
      let head = String(decoding: buffer[..<headerEnd.lowerBound], as: UTF8.self)
      let contentLength =
        head.components(separatedBy: "\r\n")
        .first { $0.lowercased().hasPrefix("content-length:") }
        .flatMap { Int($0.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) }
        ?? 0
      guard buffer.count - headerEnd.upperBound >= contentLength else { continue }
      let body = String(
        decoding: buffer[headerEnd.upperBound..<(headerEnd.upperBound + contentLength)],
        as: UTF8.self)
      let response = respond(to: head, body: body, connection: connection)
      let target = head.components(separatedBy: "\r\n").first?.split(separator: " ").dropFirst()
        .first
      let asked = target.map(String.init) ?? ""
      if !hold(client, askingAfter: asked), !isLeftUnanswered(client, asking: asked) {
        send(response, to: client)
      }
      return
    }
  }

  private func respond(to head: String, body requestBody: String, connection: Int) -> String {
    let requestLine = head.components(separatedBy: "\r\n").first ?? ""
    let parts = requestLine.split(separator: " ")
    let method = parts.first.map(String.init) ?? ""
    let path = parts.count > 1 ? String(parts[1].split(separator: "?").first ?? "") : ""
    lock.withLock {
      recorded.append("\(method) \(path)")
      connections.append(connection)
      recordedBodies.append(("\(method) \(path)", requestBody))
    }
    let (status, body): (String, String)
    if method == "GET", path.hasSuffix("/_matrix/client/v3/login") {
      // The homeserver picker reads the login flows first: a password-only server.
      status = "200 OK"
      body = #"{"flows":[{"type":"m.login.password"}]}"#
    } else if let override = response(method: method, path: path) {
      status = override.status
      body = override.body
    } else if path.hasSuffix("/_matrix/client/versions") {
      status = "200 OK"
      body = """
        {"versions":["r0.6.1","v1.1","v1.2","v1.3","v1.4","v1.5","v1.6","v1.7","v1.8","v1.9","v1.10","v1.11"],\
        "unstable_features":{"org.matrix.simplified_msc3575":true}}
        """
    } else if path.hasSuffix("/logout") {
      status = "400 Bad Request"
      body = #"{"errcode":"M_UNKNOWN","error":"Fake homeserver failure"}"#
    } else {
      status = "404 Not Found"
      body = #"{"errcode":"M_UNRECOGNIZED","error":"Unrecognized request"}"#
    }
    return Self.response(status, body)
  }

  private func response(method: String, path: String) -> (status: String, body: String)? {
    lock.withLock {
      let prefix = "\(method) "
      let forMethod = responses.first {
        $0.key.hasPrefix(prefix) && path.hasSuffix(String($0.key.dropFirst(prefix.count)))
      }
      return forMethod?.value
        ?? responses.first(where: {
          path.hasSuffix($0.key) || $0.key.hasSuffix("*") && path.contains($0.key.dropLast())
        })?.value
    }
  }

  private static func response(_ status: String, _ body: String) -> String {
    "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n"
      + "Connection: close\r\n\r\n\(body)"
  }
}

private final class RestoreFactory: @unchecked Sendable {
  private let lock = NSLock()
  private var callCount = 0
  private var shouldFail = false
  private let storeDirectory: URL
  private let sessionStore: KeychainSessionStore
  private let lockHolderName: String

  init(storeDirectory: URL, sessionStore: KeychainSessionStore, lockHolderName: String) {
    self.storeDirectory = storeDirectory
    self.sessionStore = sessionStore
    self.lockHolderName = lockHolderName
  }

  var calls: Int { lock.withLock { callCount } }

  var failNext: Bool {
    get { lock.withLock { shouldFail } }
    set { lock.withLock { shouldFail = newValue } }
  }

  func restore(_ stored: StoredSession) async throws -> ClientProxy {
    let fail = lock.withLock {
      callCount += 1
      let fail = shouldFail
      shouldFail = false
      return fail
    }
    if fail { throw AuthenticationError.network }
    try await Task.sleep(for: .milliseconds(200))
    return try await ClientProxy.restore(
      session: UserSessionMapper.sdkSession(from: stored), storeDirectory: storeDirectory,
      sessionStore: sessionStore, lockHolderName: lockHolderName,
      requestTimeout: TestLimits.slowRunner)
  }
}

private final class AppliedPolicies: @unchecked Sendable {
  private let lock = NSLock()
  private var expiries: [TimeInterval?] = []

  var all: [TimeInterval?] { lock.withLock { expiries } }

  func append(_ expiry: TimeInterval?) {
    lock.withLock { expiries.append(expiry) }
  }
}

private final class SessionChanges: @unchecked Sendable {
  private let lock = NSLock()
  private var changes: [SessionChange] = []

  var all: [SessionChange] { lock.withLock { changes } }

  func append(_ change: SessionChange) {
    lock.withLock { changes.append(change) }
  }
}

private final class LateAnswerClock: Clock, Sendable {
  typealias Instant = SteppingClock.Instant

  private let elapsed = OSAllocatedUnfairLock<Duration>(initialState: .zero)
  private let answered = OSAllocatedUnfairLock(initialState: false)
  private let delay: Duration
  private let answer: @Sendable () async -> Void

  init(after delay: Duration, answer: @escaping @Sendable () async -> Void) {
    self.delay = delay
    self.answer = answer
  }

  var hasAnswered: Bool { answered.withLock { $0 } }
  var now: Instant { Instant(offset: elapsed.withLock { $0 }) }
  var minimumResolution: Duration { .zero }

  func sleep(until deadline: Instant, tolerance: Duration?) async throws {
    let passed = elapsed.withLock { elapsed in
      elapsed = deadline.offset
      return elapsed
    }
    guard passed >= delay else { return }
    answered.withLock { $0 = true }
    await answer()
    try await Task.sleep(for: .seconds(3600))
  }
}
