import AppShared
import Domain
import DomainTestSupport
import Foundation
import Testing
import os

@testable import MatrixData

/// Tester (TWAK-66): `RoomListProxy` without a real homeserver. The session is kept in memory and the store is
/// temporary. The signed-in case uses
/// the loopback `FakeHomeserver` from `MatrixAuthenticationRepositoryTests`, so nothing leaves the machine.
@Suite(.serialized)
struct RoomListProxyTests {
  private let sessionStore: KeychainSessionStore
  private let storeDirectory: URL

  init() throws {
    let group = try #require(
      Bundle.main.object(forInfoDictionaryKey: "KeychainAccessGroup") as? String)
    sessionStore = KeychainSessionStore(
      service: "app.twake.ios.chat.tests.room-list-proxy", accessGroup: group,
      items: InMemoryKeychainItems())
    try sessionStore.delete()
    storeDirectory = FileManager.default.temporaryDirectory
      .appending(path: "RoomListProxyTests-\(UUID().uuidString)", directoryHint: .isDirectory)
  }

  private func repository() -> MatrixAuthenticationRepository {
    MatrixAuthenticationRepository.forTests(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: "tests")
  }

  private func homeserver(
    logout: (status: String, body: String) = (status: "200 OK", body: "{}")
  ) throws -> FakeHomeserver {
    try FakeHomeserver(responses: [
      "/logout": logout,
      "/sync": (status: "200 OK", body: #"{"pos":"0","lists":{},"rooms":{},"extensions":{}}"#),
      "/keys/upload": (status: "200 OK", body: #"{"one_time_key_counts":{}}"#),
      "/keys/query": (status: "200 OK", body: #"{"device_keys":{}}"#),
      "/keys/claim": (status: "200 OK", body: #"{"one_time_keys":{}}"#),
    ])
  }

  private func cleanUp() {
    try? sessionStore.delete()
    try? FileManager.default.removeItem(at: storeDirectory)
  }

  /// Before sign-in there is no client to sync: `start()` reports `notSignedIn`, and `stop()` before any start, or
  /// twice, does nothing.
  @Test func startBeforeSignInReportsNotSignedInAndStopIsSafe() async {
    defer { cleanUp() }
    let roomList = RoomListProxy(authentication: repository())
    await roomList.stop()
    await #expect(throws: RoomListError.notSignedIn) { _ = try await roomList.start() }
    await roomList.stop()
    await roomList.stop()
  }

  /// Card: logout stops sync before the session and store are cleared. This is the app's order: the chat list's Log out
  /// runs while the room list is started, then the screen goes away and its view model calls `stop()`. Logout still
  /// signs out and deletes the store and the Keychain item, the server sees no sync request after the logout request,
  /// `stop()` afterwards is safe, and the next `start()` reports `notSignedIn` instead of reusing the signed-out client.
  @Test
  func logoutWhileTheRoomListRunsStopsSyncAndSignsOut() async throws {
    defer { cleanUp() }
    let server = try homeserver()
    defer { server.stop() }
    try sessionStore.save(
      StoredSession(
        userId: "@alice:example.org", deviceId: "DEVICE", homeserverURL: server.url,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native"))
    let repository = repository()
    _ = try #require(try await repository.restoreSession())
    let roomList = RoomListProxy(authentication: repository)

    _ = try await roomList.start()

    let logoutWaitedForStop = OSAllocatedUnfairLock<Bool?>(initialState: nil)

    try await repository.logout(
      stopLimit: TestLimits.slowRunner,
      delayingStop: {
        let window = ContinuousClock.now + .seconds(5)
        var isLoggedOut = false
        while !isLoggedOut, ContinuousClock.now < window {
          try? await Task.sleep(for: .milliseconds(10))
          isLoggedOut = server.requests.contains { $0.hasSuffix("/logout") }
        }
        logoutWaitedForStop.withLock { [isLoggedOut] in $0 = !isLoggedOut }
      })

    #expect(logoutWaitedForStop.withLock { $0 } == true, "/logout did not wait for sync to stop")
    let afterLogout = try #require(server.connectedAfterLast(endingWith: "/logout"))
    let syncAfterLogout = afterLogout.filter { $0.contains("/sync") }
    #expect(syncAfterLogout.isEmpty, "sync requests after logout: \(syncAfterLogout)")
    #expect(!FileManager.default.fileExists(atPath: storeDirectory.path(percentEncoded: false)))
    #expect(try sessionStore.load() == nil)

    // What the app does next: the chat list screen goes away and its view model stops the room list.
    await roomList.stop()
    await #expect(throws: RoomListError.notSignedIn) { _ = try await roomList.start() }
  }

  @Test(arguments: [true, false])
  func logoutWaitsForALateSyncStopBeforeTheStoreIsRemoved(serverAcceptsLogout: Bool) async throws {
    defer { cleanUp() }
    let server =
      try serverAcceptsLogout
      ? homeserver()
      : homeserver(
        logout: (status: "400 Bad Request", body: #"{"errcode":"M_UNKNOWN","error":"rejected"}"#))
    defer { server.stop() }
    try sessionStore.save(
      StoredSession(
        userId: "@alice:example.org", deviceId: "DEVICE", homeserverURL: server.url,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native"))
    let repository = repository()
    _ = try #require(try await repository.restoreSession())
    let roomList = RoomListProxy(authentication: repository)
    _ = try await roomList.start()
    let storeAtStop = OSAllocatedUnfairLock<Bool?>(initialState: nil)
    let store = storeDirectory.path(percentEncoded: false)

    var failure: AuthenticationError?
    do {
      try await repository.logout(
        stopLimit: .milliseconds(50),
        finalStopLimit: TestLimits.slowRunner,
        delayingStop: {
          await server.waitUntil { $0.contains { $0.hasSuffix("/logout") } }
          let exists = FileManager.default.fileExists(atPath: store)
          storeAtStop.withLock { $0 = exists }
        })
    } catch {
      failure = error
    }

    #expect(failure == (serverAcceptsLogout ? nil : .serverNotInformed))

    #expect(storeAtStop.withLock { $0 } == true)
    #expect(!FileManager.default.fileExists(atPath: store))
    await roomList.stop()
  }

  /// On an iPhone the chat list goes away when a chat opens over it, and its view model stops the room list. Sync must
  /// keep running: the open chat's timeline lives on it, and showed no new message, nor its own sent ones, until the
  /// chat was opened again. The fake server holds the sync request until something new is set, and a running sync loop
  /// asks again once answered.
  @Test
  func stoppingTheRoomListKeepsSyncRunning() async throws {
    defer { cleanUp() }
    let server = try homeserver()
    defer { server.stop() }
    try sessionStore.save(
      StoredSession(
        userId: "@alice:example.org", deviceId: "DEVICE", homeserverURL: server.url,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native"))
    let repository = repository()
    _ = try #require(try await repository.restoreSession())
    let roomList = RoomListProxy(authentication: repository)

    _ = try await roomList.start()
    await roomList.stop()
    let syncCountAtStop = server.requests.filter { $0.contains("/sync") }.count
    server.answer(
      pathEndingWith: "/sync", with: #"{"pos":"1","lists":{},"rooms":{},"extensions":{}}"#)
    await server.waitUntil { $0.filter { $0.contains("/sync") }.count > syncCountAtStop }

    let syncCount = server.requests.filter { $0.contains("/sync") }.count
    #expect(syncCount > syncCountAtStop, "no sync request after the room list stopped")
    try await repository.logout()
  }

  private func syncWithOneRoom() -> String {
    let state = { (type: String, id: String, key: String, content: String) in
      """
      {"type":"\(type)","event_id":"\(id)","sender":"@alice:example.org","state_key":"\(key)",\
      "origin_server_ts":1,"content":\(content)}
      """
    }
    let required = [
      state("m.room.create", "$create", "", #"{"room_version":"11"}"#),
      state("m.room.member", "$join", "@alice:example.org", #"{"membership":"join"}"#),
      state("m.room.name", "$name", "", #"{"name":"Harbour"}"#),
    ]
    return """
      {"pos":"1","lists":{"all_rooms":{"count":1}},"extensions":{},"rooms":{"!harbour:example.org":{\
      "initial":true,"joined_count":1,"invited_count":0,"bump_stamp":1,\
      "required_state":[\(required.joined(separator: ","))],"timeline":[]}}}
      """
  }

  @Test
  func aNameSearchStillWorksAfterTheRoomListStoppedAndEndsAtSignOut() async throws {
    defer { cleanUp() }
    let server = try homeserver()
    defer { server.stop() }
    server.answer(pathEndingWith: "/sync", with: syncWithOneRoom())
    try sessionStore.save(
      StoredSession(
        userId: "@alice:example.org", deviceId: "DEVICE", homeserverURL: server.url,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native"))
    let repository = repository()
    _ = try #require(try await repository.restoreSession())
    let roomList = RoomListProxy(authentication: repository)
    let listed = try await roomList.start()
    await waitForValue { for await rooms in listed where !rooms.isEmpty { return } }
    await roomList.stop()

    let found = await roomList.rooms(matching: .named("Harbour"))
    let names = await waitForValue {
      for await rooms in found where !rooms.isEmpty { return rooms.map(\.name) }
      return []
    }
    #expect(names == ["Harbour"])

    try await repository.logout()
    let ended: Void? = await waitForValue(within: .seconds(30)) { for await _ in found {} }
    #expect(ended != nil)
  }

  // MARK: Tester (TWAK-66, round 2): the `RoomListRepository` contract on the proxy itself.

  /// `RoomListRepository`: the stream finishes when `stop()` is called, and a second `start()` finishes the stream of
  /// the first. The chat list view model relies on both to end its loop. Without them, the bounded wait fails the test.
  @Test
  func stopAndASecondStartFinishTheStream() async throws {
    defer { cleanUp() }
    let server = try homeserver()
    defer { server.stop() }
    try sessionStore.save(
      StoredSession(
        userId: "@alice:example.org", deviceId: "DEVICE", homeserverURL: server.url,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native"))
    let repository = repository()
    _ = try #require(try await repository.restoreSession())
    let roomList = RoomListProxy(authentication: repository)

    let first = try await roomList.start()
    let second = try await roomList.start()
    await waitForValue { for await _ in first {} }
    await roomList.stop()
    await waitForValue { for await _ in second {} }

    try await repository.logout()
  }

  /// The SDK's entries task borrows the room list. `stop()` right after `start()` cancels that task while it is still
  /// setting up its stream; the list must not be freed before the task has ended (it crashed in the SDK otherwise).
  @Test
  func stoppingRightAfterStartingManyTimesDoesNotCrash() async throws {
    defer { cleanUp() }
    let server = try homeserver()
    defer { server.stop() }
    try sessionStore.save(
      StoredSession(
        userId: "@alice:example.org", deviceId: "DEVICE", homeserverURL: server.url,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native"))
    let repository = repository()
    _ = try #require(try await repository.restoreSession())
    let roomList = RoomListProxy(authentication: repository)

    for _ in 0..<200 {
      _ = try await roomList.start()
      await roomList.stop()
    }

    try await repository.logout()
  }
}
