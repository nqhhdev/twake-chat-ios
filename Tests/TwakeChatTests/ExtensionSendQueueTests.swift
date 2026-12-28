import AppShared
import Domain
import DomainTestSupport
import Foundation
import Testing

@testable import MatrixData

@Suite(.serialized)
struct ExtensionSendQueueTests {
  private static let roomId = "!queued:example.org"
  private static let me = "@alice:example.org"

  private let sessionStore: KeychainSessionStore
  private let storeDirectory: URL

  init() throws {
    let group = try #require(
      Bundle.main.object(forInfoDictionaryKey: "KeychainAccessGroup") as? String)
    sessionStore = KeychainSessionStore(
      service: "app.twake.ios.chat.tests.extension-send-queue", accessGroup: group,
      items: InMemoryKeychainItems())
    try sessionStore.delete()
    storeDirectory = FileManager.default.temporaryDirectory
      .appending(path: "ExtensionSendQueueTests-\(UUID().uuidString)", directoryHint: .isDirectory)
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

  private func repository(_ holder: String) -> MatrixAuthenticationRepository {
    MatrixAuthenticationRepository.forTests(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: holder)
  }

  private func queueAMessage() async throws {
    let repository = repository("app")
    _ = try #require(try await repository.restoreSession())
    let client = try #require(await repository.clientProxy)
    _ = try await client.startSync()
    try await client.waitForJoinedRoom(id: Self.roomId)
    let chat = TimelineProxy(
      roomId: Self.roomId, authentication: repository, openLimit: TestLimits.slowRunner)
    _ = try await chat.open()
    await client.enableSendQueues(false)
    try await chat.send(text: "not sent yet")
    await chat.close()
    await repository.close()
    await RetiringClients.end(at: storeDirectory)
  }

  private func messagesSent(_ server: FakeHomeserver) -> Int {
    server.requests.filter { $0.contains("/send/m.room.message/") }.count
  }

  @Test
  func onlyTheAppSendsTheQueuedMessages() async throws {
    defer { cleanUp() }
    let server = try homeserver()
    defer { server.stop() }
    try await queueAMessage()

    let extensionProcess = repository("nse")
    _ = try #require(try await extensionProcess.restoreSession())
    let extensionClient = try #require(await extensionProcess.clientProxy)
    #expect(await extensionClient.isSendQueueEnabled(roomId: Self.roomId) == false)
    #expect(await extensionProcess.sendQueueEnableCount == 0)
    try await Task.sleep(for: .seconds(2))
    #expect(messagesSent(server) == 0)
    #expect(await extensionProcess.unsentWork() == UnsentWork(messages: 1))

    await AccountCallDecliner(
      locate: { [sessionStore, storeDirectory] _ in
        AccountCallDecliner.SessionLocation(
          storeDirectory: storeDirectory, sessionStore: sessionStore)
      }, released: { _ in }, requestTimeout: TestLimits.slowRunner / .seconds(1),
      roomTimeout: TestLimits.slowRunner, clientRequestTimeout: TestLimits.slowRunner
    ).decline(roomId: Self.roomId, eventId: "$ring", accountSlot: "b")
    #expect(server.requests.contains { $0.contains("/send/org.matrix.msc4310.rtc.decline/") })
    #expect(messagesSent(server) == 0)

    let app = repository("app")
    _ = try #require(try await app.restoreSession())
    #expect(await app.sendQueueEnableCount == 1)
    await server.waitUntil { requests in
      requests.contains { $0.contains("/send/m.room.message/") }
    }
    #expect(messagesSent(server) == 1)

    await extensionProcess.close()
    await app.close()
    await RetiringClients.end(at: storeDirectory)
  }
}
