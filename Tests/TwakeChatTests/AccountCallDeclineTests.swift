import AppShared
import Foundation
import MatrixData
import Testing

@Suite(.serialized)
struct AccountCallDeclineTests {
  private let sessionStore: KeychainSessionStore
  private let storeDirectory: URL

  init() throws {
    let group = try #require(
      Bundle.main.object(forInfoDictionaryKey: "KeychainAccessGroup") as? String)
    sessionStore = KeychainSessionStore(
      service: "app.twake.ios.chat.tests.account-call-decline", accessGroup: group)
    try sessionStore.delete()
    storeDirectory = FileManager.default.temporaryDirectory
      .appending(path: "AccountCallDeclineTests-\(UUID().uuidString)", directoryHint: .isDirectory)
  }

  private func cleanUp() {
    try? sessionStore.delete()
    try? FileManager.default.removeItem(at: storeDirectory)
  }

  @Test(.timeLimit(.minutes(1)))
  func decliningAnotherSlotSendsTheReferenceDecline() async throws {
    defer { cleanUp() }
    let roomId = "!call:example.org"
    let eventId = "$ring"
    let sync = """
      {"pos":"1","lists":{},"rooms":{"\(roomId)":{"name":"Call","initial":true,"required_state":[\
      {"type":"m.room.create","state_key":"","sender":"@alice:example.org","event_id":"$create",\
      "origin_server_ts":1,"content":{"room_version":"10"}},\
      {"type":"m.room.member","state_key":"@alice:example.org","sender":"@alice:example.org",\
      "event_id":"$join","origin_server_ts":1,"content":{"membership":"join"}}],\
      "timeline":[],"heroes":[],"joined_count":1,"invited_count":0,"prev_batch":"p"}},\
      "extensions":{}}
      """
    let server = try FakeHomeserver(responses: [
      "/sync": (status: "200 OK", body: sync),
      "/logout": (status: "200 OK", body: "{}"),
    ])
    defer { server.stop() }
    try sessionStore.save(
      StoredSession(
        userId: "@alice:example.org", deviceId: "DEVICE", homeserverURL: server.url,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native"))
    let decliner = AccountCallDecliner { [sessionStore, storeDirectory] _ in
      AccountCallDecliner.SessionLocation(
        storeDirectory: storeDirectory, sessionStore: sessionStore)
    }
    await decliner.decline(roomId: roomId, eventId: eventId, accountSlot: "b")
    let decline = server.requests.filter { $0.contains("org.matrix.msc4310.rtc.decline") }
    #expect(!decline.isEmpty, "requests: \(server.requests)")
    let body = server.body(containing: "org.matrix.msc4310.rtc.decline")
    let relates = body?["m.relates_to"] as? [String: Any]
    #expect(relates?["rel_type"] as? String == "m.reference")
    #expect(relates?["event_id"] as? String == eventId)
  }
}
