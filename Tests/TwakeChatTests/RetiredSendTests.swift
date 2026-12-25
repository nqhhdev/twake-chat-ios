import AppShared
import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import Testing
import os

@testable import MatrixData

private final class Retiring {
  weak var client: ClientProxy?
}

@Suite(.serialized)
struct RetiredSendTests {
  private static let roomId = "!send:example.org"
  private static let me = "@alice:example.org"

  private let sessionStore: KeychainSessionStore
  private let storeDirectory: URL

  init() throws {
    let group = try #require(
      Bundle.main.object(forInfoDictionaryKey: "KeychainAccessGroup") as? String)
    sessionStore = KeychainSessionStore(
      service: "app.twake.ios.chat.tests.retired-send", accessGroup: group,
      items: InMemoryKeychainItems())
    try sessionStore.delete()
    storeDirectory = FileManager.default.temporaryDirectory
      .appending(path: "RetiredSendTests-\(UUID().uuidString)", directoryHint: .isDirectory)
  }

  private func cleanUp() {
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

  private func repository(
    limit: Duration = .seconds(3600), clock: any Clock<Duration> = ContinuousClock(),
    holder: String = "tests"
  ) -> MatrixAuthenticationRepository {
    MatrixAuthenticationRepository(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: holder,
      retireLimit: limit, retireClock: clock, restoreClient: nil)
  }

  private func signIn(_ repository: MatrixAuthenticationRepository) async throws -> Retiring {
    _ = try #require(try await repository.restoreSession())
    let client = try #require(await repository.clientProxy)
    _ = try await client.startSync()
    try await client.waitForJoinedRoom(id: Self.roomId)
    let retiring = Retiring()
    retiring.client = client
    return retiring
  }

  private func queueMessage(
    in repository: MatrixAuthenticationRepository, of retiring: Retiring
  ) async throws {
    let timeline = TimelineProxy(
      roomId: Self.roomId, authentication: repository, openLimit: TestLimits.slowRunner)
    _ = try await timeline.open()
    await retiring.client?.enableSendQueues(false)
    try await timeline.send(text: "sent just before the switch")
    await timeline.close()
  }

  private func messagesSent(_ server: FakeHomeserver) -> Int {
    server.requests.filter { $0.contains("/send/m.room.message/") }.count
  }

  @Test
  func theAppsQueuedEventsCountAsSendsUntilSent() async throws {
    defer { cleanUp() }
    let server = try homeserver()
    defer { server.stop() }
    let repository = repository(holder: "app")
    let retiring = try await signIn(repository)
    await waitUntil { await repository.isWatchingSends }
    try await queueMessage(in: repository, of: retiring)

    await waitUntil { repository.sends.pending == 1 }
    repository.sends.block(Self.roomId, at: "failed", recovers: true)
    #expect(repository.sends.pending == 0)
    retiring.client?.queuesResumed.withLock { $0 }?()
    #expect(repository.sends.pending == 1)

    await retiring.client?.enableSendQueues()
    await waitUntil { repository.sends.pending == 0 }
    await repository.close()
    await RetiringClients.end(at: storeDirectory)
  }

  @Test
  func aMessageQueuedBeforeClosingIsSentFirst() async throws {
    defer { cleanUp() }
    let server = try homeserver()
    defer { server.stop() }
    let repository = repository()
    let retiring = try await signIn(repository)
    try await queueMessage(in: repository, of: retiring)

    await repository.close()

    #expect(await repository.clientProxy == nil)
    #expect(retiring.client != nil)
    #expect(messagesSent(server) == 0)
    do {
      let held = try #require(retiring.client)
      await #expect(throws: (any Error).self) { _ = try await held.startSync() }
    }
    await retiring.client?.enableSendQueues()
    await server.waitUntil { requests in
      requests.contains { $0.contains("/send/m.room.message/") }
    }
    await waitUntil(within: .seconds(60)) { retiring.client == nil }
  }

  @Test
  func afterSigningOutUploadsAreRefused() async throws {
    defer { cleanUp() }
    let server = try homeserver()
    defer { server.stop() }
    let repository = repository()
    _ = try await signIn(repository)
    let client = try #require(await repository.clientProxy)
    try client.uploads.check()

    try? await repository.logout()

    await #expect(throws: CancellationError.self) { try await client.uploads.run {} }
  }

  @Test
  func aRunningUploadFinishesAfterASwitchAndTheRetiredClientThenRefusesMore() async throws {
    defer { cleanUp() }
    let server = try homeserver()
    defer { server.stop() }
    let repository = repository()
    _ = try await signIn(repository)
    let client = try #require(await repository.clientProxy)
    let release = repository.sends.hold(in: Self.roomId)
    let answer = AsyncStream<Void>.makeStream()
    let isStarted = OSAllocatedUnfairLock(initialState: false)
    let upload = Task {
      try await client.uploads.run {
        isStarted.withLock { $0 = true }
        for await _ in answer.stream { break }
        try Task.checkCancellation()
        return "mxc://example.org/sent"
      }
    }
    await waitUntil { isStarted.withLock { $0 } }

    await repository.close()

    try client.uploads.check()
    answer.continuation.yield()
    #expect(try await upload.value == "mxc://example.org/sent")
    release()
    await waitUntil(within: .seconds(60)) {
      do {
        try client.uploads.check()
        return false
      } catch {
        return true
      }
    }
    await RetiringClients.end(at: storeDirectory)
  }

  @Test
  func anUnansweredSendIsGivenUpAfterTheLimit() async throws {
    defer { cleanUp() }
    let server = try homeserver()
    let clock = TestClock()
    let repository = repository(limit: .seconds(3), clock: clock)
    let retiring = try await signIn(repository)
    try await queueMessage(in: repository, of: retiring)
    server.stop()

    await repository.close()

    await waitUntil { clock.sleeperCount > 0 }
    clock.advance(by: .milliseconds(2900))
    await waitUntil { clock.sleeperCount > 0 }
    #expect(retiring.client != nil)
    clock.advance(by: .milliseconds(7100))
    await waitUntil(within: .seconds(60)) { retiring.client == nil }
  }

  @Test
  func aClosedClientSendsNothingMore() async throws {
    defer { cleanUp() }
    let server = try homeserver()
    defer { server.stop() }
    let repository = repository()
    let retiring = try await signIn(repository)
    try await queueMessage(in: repository, of: retiring)
    let client = try #require(await repository.clientProxy)
    await client.enableSendQueues()
    await server.waitUntil { requests in
      requests.contains { $0.contains("/send/m.room.message/") }
    }
    #expect(await client.isSendQueueEnabled(roomId: Self.roomId) == true)

    await client.close()

    #expect(await client.isSendQueueEnabled(roomId: Self.roomId) == false)
    await repository.close()
    await RetiringClients.end(at: storeDirectory)
  }

  @Test
  func anUnsentMessageStaysInTheStoreAndALaterClientSendsIt() async throws {
    defer { cleanUp() }
    let server = try homeserver()
    defer { server.stop() }
    let first = repository(limit: .seconds(1))
    let retiring = try await signIn(first)
    try await queueMessage(in: first, of: retiring)
    await first.close()
    await waitUntil(within: .seconds(60)) { retiring.client == nil }
    #expect(messagesSent(server) == 0)

    let second = repository()
    _ = try #require(try await second.restoreSession())

    await server.waitUntil { requests in
      requests.contains { $0.contains("/send/m.room.message/") }
    }
    #expect(await second.clientProxy?.isSendQueueEnabled(roomId: Self.roomId) != false)
    await second.close()
    await RetiringClients.end(at: storeDirectory)
  }

  @Test
  func signingInAgainOnTheStoreClosesTheRetiringClientFirst() async throws {
    defer { cleanUp() }
    let server = try homeserver()
    defer { server.stop() }
    let first = repository()
    let retiring = try await signIn(first)
    try await queueMessage(in: first, of: retiring)
    await first.close()
    #expect(retiring.client != nil)

    let second = repository()
    _ = try #require(try await second.restoreSession())

    await waitUntil { retiring.client == nil }
    await second.close()
    await RetiringClients.end(at: storeDirectory)
  }

  @Test
  func aDeclineUnderWayKeepsTheClientUntilItIsDone() async throws {
    defer { cleanUp() }
    let server = try homeserver()
    defer { server.stop() }
    let repository = repository()
    let retiring = try await signIn(repository)
    retiring.client?.beginWork()

    await repository.close()

    #expect(retiring.client != nil)
    retiring.client?.endWork()
    await waitUntil(within: .seconds(60)) { retiring.client == nil }
  }

  @Test
  func closingStopsSyncForGoodEvenWhileTheClientIsHeld() async throws {
    defer { cleanUp() }
    let server = try homeserver()
    defer { server.stop() }
    let repository = repository()
    _ = try #require(try await repository.restoreSession())
    let client = try #require(await repository.clientProxy)
    _ = try await client.startSync()

    await repository.close()

    await #expect(throws: (any Error).self) { _ = try await client.startSync() }
  }

  @Test
  func syncDoesNotStartWhenClosedWhileItWasStarting() async throws {
    defer { cleanUp() }
    let server = try homeserver()
    defer { server.stop() }
    let repository = repository()
    _ = try #require(try await repository.restoreSession())
    let client = try #require(await repository.clientProxy)

    await #expect(throws: (any Error).self) {
      _ = try await client.startSync(beforeRunning: { await client.close() })
    }
  }
}
