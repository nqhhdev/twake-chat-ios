import AppShared
import DomainTestSupport
import Foundation
import Testing

@testable import MatrixData

@Suite(.serialized)
struct AccountMissedCallCheckTests {
  private let roomId = "!call:example.org"

  private func check(_ server: FakeHomeserver) throws -> AccountMissedCallCheck {
    let group = try #require(
      Bundle.main.object(forInfoDictionaryKey: "KeychainAccessGroup") as? String)
    let sessionStore = KeychainSessionStore(
      service: "app.twake.ios.chat.tests.missed-call", accessGroup: group,
      items: InMemoryKeychainItems())
    try sessionStore.save(
      StoredSession(
        userId: "@alice:example.org", deviceId: "DEVICE", homeserverURL: server.url,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native"))
    return AccountMissedCallCheck { _ in
      AccountCallDecliner.SessionLocation(
        storeDirectory: FileManager.default.temporaryDirectory, sessionStore: sessionStore)
    }
  }

  private func server(pushRules: (status: String, body: String)) throws -> FakeHomeserver {
    try FakeHomeserver(responses: [
      "/event/%24ring": (
        status: "200 OK",
        body: #"{"sender":"@bob:example.org","origin_server_ts":1700000000000}"#
      ),
      "/state": (status: "200 OK", body: "[]"),
      "/m.reference": (status: "200 OK", body: #"{"chunk":[]}"#),
      "/pushrules/": pushRules,
    ])
  }

  @Test func aRingTheServerKnowsNothingElseAboutIsMissed() async throws {
    let server = try server(pushRules: (status: "200 OK", body: #"{"global":{}}"#))
    defer { server.stop() }

    let isMissed = try await check(server).isMissed(
      roomId: roomId, eventId: "$ring", accountSlot: "b")

    #expect(isMissed)
  }

  @Test func anUnansweredQuestionIsNotAMissedCall() async throws {
    let server = try server(pushRules: (status: "500 Internal Server Error", body: "{}"))
    defer { server.stop() }

    let isMissed = try await check(server).isMissed(
      roomId: roomId, eventId: "$ring", accountSlot: "b")

    #expect(!isMissed)
  }
}
