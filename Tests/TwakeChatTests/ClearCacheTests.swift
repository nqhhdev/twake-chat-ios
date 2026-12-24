import AppShared
import Domain
import DomainTestSupport
import Foundation
import Testing

@testable import MatrixData

private final class Changes: @unchecked Sendable {
  private let lock = NSLock()
  private var changes: [SessionChange] = []

  var all: [SessionChange] { lock.withLock { changes } }

  func append(_ change: SessionChange) {
    lock.withLock { changes.append(change) }
  }
}

@Suite(.serialized)
struct ClearCacheTests {
  private static let roomId = "!clear:example.org"
  private static let me = "@alice:example.org"

  private let sessionStore: KeychainSessionStore
  private let storeDirectory: URL
  private let changes = Changes()

  init() throws {
    let group = try #require(
      Bundle.main.object(forInfoDictionaryKey: "KeychainAccessGroup") as? String)
    sessionStore = KeychainSessionStore(
      service: "app.twake.ios.chat.tests.clear-cache", accessGroup: group,
      items: InMemoryKeychainItems())
    try sessionStore.delete()
    storeDirectory = FileManager.default.temporaryDirectory
      .appending(path: "ClearCacheTests-\(UUID().uuidString)", directoryHint: .isDirectory)
  }

  private var dataDirectory: URL {
    storeDirectory.appending(path: "data", directoryHint: .isDirectory)
  }

  private func cleanUp() {
    try? FileManager.default.setAttributes(
      [.posixPermissions: 0o700], ofItemAtPath: dataDirectory.path(percentEncoded: false))
    try? sessionStore.delete()
    try? FileManager.default.removeItem(at: storeDirectory)
  }

  private func homeserver() throws -> FakeHomeserver {
    let sync = """
      {"pos":"1","lists":{"all_rooms":{"count":1}},"extensions":{},"rooms":{"\(Self.roomId)":{\
      "initial":true,"joined_count":1,"invited_count":0,"required_state":[\
      {"type":"m.room.create","state_key":"","sender":"\(Self.me)","event_id":"$create",\
      "origin_server_ts":1,"content":{"room_version":"10"}},\
      {"type":"m.room.member","state_key":"\(Self.me)","sender":"\(Self.me)",\
      "event_id":"$join","origin_server_ts":1,"content":{"membership":"join"}}],\
      "timeline":[]}}}
      """
    let notFound = (
      status: "404 Not Found", body: #"{"errcode":"M_NOT_FOUND","error":"Not found"}"#
    )
    let server = try FakeHomeserver(responses: [
      "/sync": (status: "200 OK", body: sync),
      "/state/m.room.encryption": notFound,
      "/state/m.room.encryption/": notFound,
      "/send/m.room.message/*": (status: "200 OK", body: #"{"event_id":"$sent"}"#),
    ])
    try sessionStore.save(
      StoredSession(
        userId: Self.me, deviceId: "DEVICE", homeserverURL: server.url,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native"))
    return server
  }

  private func repository() -> MatrixAuthenticationRepository {
    let changes = changes
    return MatrixAuthenticationRepository(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: "tests",
      onSessionChange: { changes.append($0) })
  }

  private func signIn(_ repository: MatrixAuthenticationRepository) async throws {
    _ = try #require(try await repository.restoreSession())
    let client = try #require(await repository.clientProxy)
    _ = try await client.startSync()
    _ = try await client.room(id: Self.roomId)
  }

  private func timeline(
    _ repository: MatrixAuthenticationRepository, threadRoot: String? = nil
  ) async throws -> TimelineProxy {
    let timeline = TimelineProxy(
      roomId: Self.roomId, authentication: repository, threadRoot: threadRoot)
    _ = try await timeline.open()
    return timeline
  }

  private func messagesSent(_ server: FakeHomeserver) -> Int {
    server.requests.filter { $0.contains("/send/m.room.message/") }.count
  }

  @Test
  func unsentMessagesAndDraftsAreCountedBeforeClearing() async throws {
    defer { cleanUp() }
    let server = try homeserver()
    defer { server.stop() }
    let repository = repository()
    try await signIn(repository)
    #expect(await repository.unsentWork() == UnsentWork())

    let chat = try await timeline(repository)
    await repository.clientProxy?.enableSendQueues(false)
    try await chat.send(text: "not sent yet")
    await chat.saveDraft("a draft")
    await chat.close()

    #expect(await repository.unsentWork() == UnsentWork(messages: 1, drafts: 1))
    await repository.close()
    await RetiringClients.end(at: storeDirectory)
  }

  @Test
  func afterClearingANewClientSendsAndKeepsTheMarks() async throws {
    defer { cleanUp() }
    let server = try homeserver()
    defer { server.stop() }
    let first = repository()
    try await signIn(first)
    try first.mustEncryptRooms.add("!marked:example.org")
    let other = storeDirectory.deletingLastPathComponent()
      .appending(path: "ClearCacheTests-other-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: other) }
    let otherStore = other.appending(path: "matrix-sdk-state.sqlite3")
    try Data("other account".utf8).write(to: otherStore)
    let cryptoStore = dataDirectory.appending(path: "matrix-sdk-crypto.sqlite3")

    try await first.clearCache()

    #expect(changes.all == [.storeCleared(failed: false)])
    #expect(await first.clientProxy == nil)
    #expect(try sessionStore.load()?.deviceId == "DEVICE")
    #expect(FileManager.default.fileExists(atPath: cryptoStore.path(percentEncoded: false)))
    #expect(first.mustEncryptRooms.contains("!marked:example.org"))
    #expect(try Data(contentsOf: otherStore) == Data("other account".utf8))

    let second = repository()
    try await signIn(second)
    let chat = try await timeline(second)
    try await chat.send(text: "after clearing")
    await server.waitUntil { requests in
      requests.contains { $0.contains("/send/m.room.message/") }
    }
    #expect(messagesSent(server) == 1)
    await chat.close()
    await second.close()
    await RetiringClients.end(at: storeDirectory)
  }

  @Test
  func aSecondClearWhileClearingDoesNothing() async throws {
    defer { cleanUp() }
    let server = try homeserver()
    defer { server.stop() }
    let repository = repository()
    try await signIn(repository)

    async let first: Void = repository.clearCache()
    async let second: Void = repository.clearCache()
    var refused = 0
    do { try await first } catch { refused += 1 }
    do { try await second } catch { refused += 1 }

    #expect(refused == 1)
    #expect(changes.all == [.storeCleared(failed: false)])
  }

  @Test
  func aFailedClearIsReportedAndANewClientStillWorks() async throws {
    defer { cleanUp() }
    let server = try homeserver()
    defer { server.stop() }
    let first = repository()
    try await signIn(first)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o500], ofItemAtPath: dataDirectory.path(percentEncoded: false))
    let clock = ContinuousClock()

    var started = clock.now
    await #expect(throws: SettingsError.requestFailed) { try await first.clearCache() }
    let clearing = clock.now - started

    #expect(changes.all == [.storeCleared(failed: true)])
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o700], ofItemAtPath: dataDirectory.path(percentEncoded: false))
    let second = repository()
    started = clock.now
    _ = try #require(try await second.restoreSession())
    let restoring = clock.now - started
    let client = try #require(await second.clientProxy)
    started = clock.now
    _ = try await client.startSync()
    let starting = clock.now - started
    started = clock.now
    _ = try #require(try await client.room(id: Self.roomId))
    let finding = clock.now - started
    started = clock.now
    await second.close()
    await RetiringClients.end(at: storeDirectory)
    let closing = clock.now - started

    let steps = [clearing, restoring, starting, finding, closing]
    #expect(
      steps.allSatisfy { $0 < .seconds(60) },
      "clear, restore, sync, room, close: \(steps)")
  }
}
