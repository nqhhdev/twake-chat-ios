import AppShared
import Domain
import DomainTestSupport
import Foundation
import Testing

@testable import MatrixData

private struct IdleAssertions: BackgroundAssertions {
  @MainActor func begin(_ name: String) -> @MainActor @Sendable () -> Void { {} }
}

@Suite(.serialized)
struct ElementCallReleaseTests {
  private static let roomId = "!call:example.org"
  private static let me = "@alice:example.org"

  private let sessionStore: KeychainSessionStore
  private let storeDirectory: URL

  init() throws {
    let group = try #require(
      Bundle.main.object(forInfoDictionaryKey: "KeychainAccessGroup") as? String)
    sessionStore = KeychainSessionStore(
      service: "app.twake.ios.chat.tests.element-call-release", accessGroup: group,
      items: InMemoryKeychainItems())
    try sessionStore.delete()
    storeDirectory = FileManager.default.temporaryDirectory
      .appending(path: "ElementCallReleaseTests-\(UUID().uuidString)", directoryHint: .isDirectory)
  }

  private func cleanUp() {
    try? sessionStore.delete()
    try? FileManager.default.removeItem(at: storeDirectory)
  }

  private var sync: String {
    """
    {"pos":"1","lists":{"all_rooms":{"count":1}},"extensions":{},"rooms":{"\(Self.roomId)":{\
    "initial":true,"joined_count":1,"invited_count":0,"required_state":[\
    {"type":"m.room.create","state_key":"","sender":"\(Self.me)","event_id":"$create",\
    "origin_server_ts":1,"content":{"room_version":"10"}},\
    {"type":"m.room.member","state_key":"\(Self.me)","sender":"\(Self.me)",\
    "event_id":"$join","origin_server_ts":1,"content":{"membership":"join"}}],\
    "timeline":[]}}}
    """
  }

  private var directSync: String {
    let direct = #"{"@bob:example.org":["\#(Self.roomId)"]}"#
    let accountData = #"{"global":[{"type":"m.direct","content":\#(direct)}]}"#
    return sync.replacingOccurrences(
      of: #""extensions":{}"#, with: #""extensions":{"account_data":\#(accountData)}"#)
  }

  private func followed(by otherRooms: Int, in response: String) -> String {
    let others = (0..<otherRooms).map { index in
      """
      "!zz\(index):example.org":{"initial":true,"joined_count":1,"invited_count":0,\
      "required_state":[{"type":"m.room.create","state_key":"","sender":"\(Self.me)",\
      "event_id":"$create\(index)","origin_server_ts":1,"content":{"room_version":"10"}}],\
      "timeline":[]}
      """
    }
    return response.replacingOccurrences(
      of: #""rooms":{"#, with: #""rooms":{"# + others.map { $0 + "," }.joined())
  }

  private func withCalls(
    isDirect: Bool = false, otherRooms: Int = 0,
    _ body: (ElementCallProxy, ClientProxy, URL, FakeHomeserver) async throws -> Void
  ) async throws {
    defer { cleanUp() }
    let notFound = (
      status: "404 Not Found", body: #"{"errcode":"M_NOT_FOUND","error":"Not found"}"#
    )
    let response = followed(by: otherRooms, in: isDirect ? directSync : sync)
    let server = try FakeHomeserver(responses: [
      "/sync": (status: "200 OK", body: response),
      "/state/m.room.encryption": notFound,
      "/state/m.room.encryption/": notFound,
    ])
    defer { server.stop() }
    try sessionStore.save(
      StoredSession(
        userId: Self.me, deviceId: "DEVICE", homeserverURL: server.url,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native"))
    let repository = MatrixAuthenticationRepository.forTests(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: "tests")
    _ = try #require(try await repository.restoreSession())
    let client = try #require(await repository.clientProxy)
    try await client.waitForJoinedRoom(id: Self.roomId)
    let calls = ElementCallProxy(
      authentication: repository, fallbackURL: nil, clientId: "tests",
      background: IdleAssertions())
    try await body(
      calls, client, try #require(URL(string: "https://call.example.org")), server)
    try? await repository.logout()
  }

  @Test
  func theWidgetAddressCarriesTheThemeTextSizeAndLobbyChoice() async throws {
    try await withCalls { calls, client, base, _ in
      let session = try await calls.session(
        roomId: Self.roomId, intent: .join,
        presentation: CallPresentation(colorScheme: .dark, fontScale: 1.35, skipLobby: true),
        client: client, base: base)
      let fragment = try #require(session.url.fragment())
      let parameters = fragment.split(separator: "&").map(String.init)
      let widgetId = try #require(session.widgetId)
      #expect(parameters.contains { $0.hasSuffix("widgetId=\(widgetId)") })
      #expect(parameters.contains { $0.hasSuffix("theme=dark") })
      #expect(parameters.contains { $0.hasSuffix("fontScale=1.35") })
      #expect(parameters.contains { $0.hasSuffix("skipLobby=true") })
      await session.end()
    }
  }

  @Test
  func aVoiceAnswerInADirectChatAsksForTheVoiceCall() async throws {
    try await withCalls(isDirect: true) { calls, client, base, _ in
      let session = try await calls.session(
        roomId: Self.roomId, intent: .join,
        presentation: CallPresentation(colorScheme: .light, isVoice: true),
        client: client, base: base)
      let fragment = try #require(session.url.fragment())
      let parameters = fragment.split(separator: "&").map(String.init)
      #expect(parameters.contains { $0.hasSuffix("intent=join_existing_dm_voice") })
      #expect(!parameters.contains { $0.contains("skipLobby") })
      #expect(parameters.contains { $0.hasSuffix("theme=light") })
      await session.end()
    }
  }

  @Test
  func aVoiceStartLeavesTheLobbyToTheElementCallServer() async throws {
    try await withCalls(isDirect: true) { calls, client, base, _ in
      let session = try await calls.session(
        roomId: Self.roomId, intent: .start, presentation: CallPresentation(isVoice: true),
        client: client, base: base)
      let fragment = try #require(session.url.fragment())
      let parameters = fragment.split(separator: "&").map(String.init)
      #expect(parameters.contains { $0.hasSuffix("intent=start_call_dm_voice") })
      #expect(!parameters.contains { $0.contains("skipLobby") })
      await session.end()
    }
  }

  @Test
  func aRoomIsReturnedOnlyOnceItsWholeSyncResponseIsProcessed() async throws {
    try await withCalls(isDirect: true, otherRooms: 6_000) { calls, client, base, _ in
      let session = try await calls.session(
        roomId: Self.roomId, intent: .start, client: client, base: base)
      let fragment = try #require(session.url.fragment())
      let parameters = fragment.split(separator: "&").map(String.init)
      #expect(parameters.contains { $0.hasSuffix("intent=start_call_dm") })
      await session.end()
    }
  }

  @Test
  func endingACallStopsItsWidgetDriver() async throws {
    try await withCalls { calls, client, base, server in
      let session = try await calls.session(
        roomId: Self.roomId, intent: .join, client: client, base: base)
      let messages = await session.messagesToWidget()
      let reading = Task { for await _ in messages {} }
      await waitUntil { session.isAwaitingMessage }

      await session.end()

      let stopped = await waitForValue(within: .seconds(60)) { () -> Bool in
        await session.running.value
        await reading.value
        return true
      }
      #expect(stopped == true, "\(server.requests)")
    }
  }
}
