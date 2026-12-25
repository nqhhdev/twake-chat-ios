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
    return AccountMissedCallCheck(
      locate: { _ in
        AccountCallDecliner.SessionLocation(
          storeDirectory: FileManager.default.temporaryDirectory, sessionStore: sessionStore)
      },
      requestTimeout: TimeInterval(TestLimits.slowRunnerSeconds))
  }

  private func server(
    state: String = "[]", relations: String = #"{"chunk":[]}"#,
    pushRules: (status: String, body: String) = (status: "200 OK", body: #"{"global":{}}"#)
  ) throws -> FakeHomeserver {
    try FakeHomeserver(responses: [
      "/event/%24ring": (
        status: "200 OK",
        body: #"{"sender":"@bob:example.org","origin_server_ts":1700000000000}"#
      ),
      "/state": (status: "200 OK", body: state),
      "/m.reference": (status: "200 OK", body: relations),
      "/pushrules/": pushRules,
    ])
  }

  private func start(_ server: FakeHomeserver) async throws -> Date? {
    defer { server.stop() }
    return try await check(server).missedRingStart(
      roomId: roomId, eventId: "$ring", accountSlot: "b")
  }

  private func member(content: String, sentAt: Int) -> String {
    """
    [{"type":"org.matrix.msc3401.call.member","sender":"@alice:example.org",\
    "origin_server_ts":\(sentAt),"content":\(content)}]
    """
  }

  @Test func aRingTheServerKnowsNothingElseAboutIsMissedSinceItWasSent() async throws {
    let start = try await start(server())

    #expect(start == Date(timeIntervalSince1970: 1_700_000_000))
  }

  @Test func anUnansweredQuestionIsNotAMissedCall() async throws {
    let start = try await start(
      server(pushRules: (status: "500 Internal Server Error", body: "{}")))

    #expect(start == nil)
  }

  @Test func aMembershipOfAnotherOwnDeviceMeansItWasAnswered() async throws {
    let now = Int(Date().timeIntervalSince1970 * 1000)
    let start = try await start(
      server(state: member(content: #"{"device_id":"LAPTOP"}"#, sentAt: now)))

    #expect(start == nil)
  }

  @Test func aMembershipLeftAfterTheRingMeansItWasAnswered() async throws {
    let start = try await start(server(state: member(content: "{}", sentAt: 1_700_000_005_000)))

    #expect(start == nil)
  }

  @Test func anOwnDeclineIsNotAMissedCall() async throws {
    let start = try await start(
      server(relations: #"{"chunk":[{"sender":"@alice:example.org"}]}"#))

    #expect(start == nil)
  }
}
