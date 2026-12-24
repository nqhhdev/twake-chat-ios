import AppShared
import Domain
import Foundation
import Testing

@testable import MatrixData

@Suite(.serialized)
struct LeaveRoomHomeserverTests {
  private static let roomId = "!news:example.org"
  private static let me = "@alice:example.org"

  private let sessionStore: KeychainSessionStore
  private let storeDirectory: URL

  init() throws {
    let group = try #require(
      Bundle.main.object(forInfoDictionaryKey: "KeychainAccessGroup") as? String)
    sessionStore = KeychainSessionStore(
      service: "app.twake.ios.chat.tests.leave-room", accessGroup: group,
      items: InMemoryKeychainItems())
    try sessionStore.delete()
    storeDirectory = FileManager.default.temporaryDirectory
      .appending(path: "LeaveRoomTests-\(UUID().uuidString)", directoryHint: .isDirectory)
  }

  private func sync() -> String {
    let event = { (type: String, id: String, key: String, content: String) in
      """
      {"type":"\(type)","event_id":"\(id)","sender":"\(Self.me)","state_key":"\(key)",\
      "origin_server_ts":1,"content":\(content)}
      """
    }
    let state = [
      event("m.room.create", "$create", "", #"{"room_version":"11"}"#),
      event("m.room.member", "$join", Self.me, #"{"membership":"join"}"#),
    ]
    return """
      {"pos":"1","lists":{"all_rooms":{"count":1}},"extensions":{},"rooms":{"\(Self.roomId)":{\
      "initial":true,"joined_count":1,"invited_count":0,"bump_stamp":1,\
      "required_state":[\(state.joined(separator: ","))],"timeline":[]}}}
      """
  }

  @Test
  func leavingDropsWhatWasNotSentYet() async throws {
    defer {
      try? sessionStore.delete()
      try? FileManager.default.removeItem(at: storeDirectory)
    }
    let server = try FakeHomeserver(responses: [
      "/sync": (status: "200 OK", body: sync()),
      "/state/m.room.encryption/": (
        status: "404 Not Found", body: #"{"errcode":"M_NOT_FOUND","error":"Not found"}"#
      ),
      "/leave": (status: "200 OK", body: "{}"),
      "/logout": (status: "200 OK", body: "{}"),
    ])
    defer { server.stop() }
    try sessionStore.save(
      StoredSession(
        userId: Self.me, deviceId: "DEVICE", homeserverURL: server.url,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native"))
    let repository = MatrixAuthenticationRepository(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: "tests")
    _ = try #require(try await repository.restoreSession())
    let client = try #require(await repository.clientProxy)
    _ = try await client.startSync()
    _ = try await client.room(id: Self.roomId)
    let timeline = TimelineProxy(roomId: Self.roomId, authentication: repository)
    _ = try await timeline.open()
    await client.enableSendQueues(false)
    try await timeline.send(text: "Still waiting")
    let rooms = RoomListProxy(authentication: repository)
    #expect(await rooms.unsentInRoom(roomId: Self.roomId)?.messages == 1)

    try await rooms.leave(roomId: Self.roomId)

    #expect(await rooms.unsentInRoom(roomId: Self.roomId)?.messages == 0)
    await #expect(throws: TimelineError.requestFailed) { try await timeline.send(text: "Late") }
    #expect(!server.requests.contains { $0.contains("/send/") })
    await timeline.close()
    try await repository.logout()
  }
}
