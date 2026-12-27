import AppShared
import Domain
import Foundation
import Testing

@testable import MatrixData

@Suite(.serialized)
struct RoomRolesHomeserverTests {
  private static let roomId = "!team:example.org"
  private static let me = "@alice:example.org"
  private static let powerLevels = "/state/m.room.power_levels/"
  private static let stored = #"""
    {"users": {"@alice:example.org": 100, "@bob:example.org": "50"}, "kick": "60",
     "events": {"m.room.power_levels": 100, "x.custom": "7"}, "x.unknown": {"keep": true}}
    """#
  private static let change = RoomRolesChange(target: .action(.invite), from: 0, to: 50)

  private let sessionStore: KeychainSessionStore
  private let storeDirectory: URL

  init() throws {
    let group = try #require(
      Bundle.main.object(forInfoDictionaryKey: "KeychainAccessGroup") as? String)
    sessionStore = KeychainSessionStore(
      service: "app.twake.ios.chat.tests.room-roles", accessGroup: group,
      items: InMemoryKeychainItems())
    try sessionStore.delete()
    storeDirectory = FileManager.default.temporaryDirectory
      .appending(path: "RoomRolesTests-\(UUID().uuidString)", directoryHint: .isDirectory)
  }

  private func cleanUp() {
    try? sessionStore.delete()
    try? FileManager.default.removeItem(at: storeDirectory)
  }

  private func sync() -> String {
    let state = { (type: String, id: String, key: String, content: String) in
      """
      {"type":"\(type)","event_id":"\(id)","sender":"\(Self.me)","state_key":"\(key)",\
      "origin_server_ts":1,"content":\(content)}
      """
    }
    let required = [
      state("m.room.create", "$create", "", #"{"room_version":"11"}"#),
      state("m.room.member", "$join", Self.me, #"{"membership":"join"}"#),
    ]
    return """
      {"pos":"1","lists":{"all_rooms":{"count":1}},"extensions":{},"rooms":{"\(Self.roomId)":{\
      "initial":true,"joined_count":1,"invited_count":0,"bump_stamp":1,\
      "required_state":[\(required.joined(separator: ","))],"timeline":[]}}}
      """
  }

  private func homeserver(
    levels: (status: String, body: String) = ("200 OK", stored),
    write: (status: String, body: String) = ("200 OK", #"{"event_id":"$levels"}"#)
  ) throws -> FakeHomeserver {
    let notFound = #"{"errcode":"M_NOT_FOUND","error":"Not found"}"#
    let server = try FakeHomeserver(responses: [
      "/sync": (status: "200 OK", body: sync()),
      "/state/m.room.encryption/": (status: "404 Not Found", body: notFound),
      "/state/m.room.create/": (status: "200 OK", body: #"{"room_version":"11"}"#),
      "/joined_members": (status: "200 OK", body: #"{"joined":{"@alice:example.org":{}}}"#),
      "GET \(Self.powerLevels)": levels,
      "PUT \(Self.powerLevels)": write,
      "/logout": (status: "200 OK", body: "{}"),
    ])
    try sessionStore.save(
      StoredSession(
        userId: Self.me, deviceId: "DEVICE", homeserverURL: server.url,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native"))
    return server
  }

  private func signedIn() async throws -> (MatrixAuthenticationRepository, RoomDetailsProxy) {
    let repository = MatrixAuthenticationRepository.forTests(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: "tests")
    _ = try #require(try await repository.restoreSession())
    let client = try #require(await repository.clientProxy)
    _ = try await client.startSync()
    try await client.waitForJoinedRoom(id: Self.roomId)
    return (repository, RoomDetailsProxy(authentication: repository))
  }

  private func written(_ server: FakeHomeserver) -> [String] {
    server.requests.filter { $0.hasPrefix("PUT ") && $0.hasSuffix(Self.powerLevels) }
  }

  @Test func thePowerLevelsAreReadLastRightBeforeTheWrite() async throws {
    defer { cleanUp() }
    let server = try homeserver()
    defer { server.stop() }
    let (repository, details) = try await signedIn()
    let before = server.requests.count

    _ = try await details.applyRoles([Self.change], roomId: Self.roomId)

    let ours = server.requests.dropFirst(before).filter {
      $0.hasSuffix(Self.powerLevels) || $0.hasSuffix("/state/m.room.create/")
        || $0.hasSuffix("/joined_members")
    }
    #expect(
      ours.map { "\($0.prefix(3)) \($0.split(separator: "/").last ?? "")" } == [
        "GET m.room.create", "GET joined_members", "GET m.room.power_levels",
        "PUT m.room.power_levels",
      ])
    try await repository.logout()
  }

  @Test func onlyTheChangedKeyIsWrittenOverWhatTheServerHolds() async throws {
    defer { cleanUp() }
    let server = try homeserver()
    defer { server.stop() }
    let (repository, details) = try await signedIn()

    _ = try await details.applyRoles([Self.change], roomId: Self.roomId)

    let body = try #require(server.lastBody(ofPathEndingWith: Self.powerLevels))
    var expected = try #require(
      try JSONSerialization.jsonObject(with: Data(Self.stored.utf8)) as? [String: Any])
    expected["invite"] = 50
    #expect(body as NSDictionary == expected as NSDictionary)
    try await repository.logout()
  }

  @Test(arguments: [
    ("404 Not Found", #"{"errcode":"M_NOT_FOUND","error":"Not found"}"#),
    ("500 Internal Server Error", "{}"),
    ("200 OK", #"{"users":{"@alice:example.org":"high"}}"#),
  ])
  func nothingIsWrittenWhenTheLevelsCannotBeRead(status: String, answer: String) async throws {
    defer { cleanUp() }
    let server = try homeserver(levels: (status, answer))
    defer { server.stop() }
    let (repository, details) = try await signedIn()

    await #expect(throws: RoomRolesError.unreadable) {
      _ = try await details.applyRoles([Self.change], roomId: Self.roomId)
    }

    #expect(written(server).isEmpty)
    try await repository.logout()
  }

  @Test func aRefusedWriteSaysSo() async throws {
    defer { cleanUp() }
    let server = try homeserver(
      write: ("403 Forbidden", #"{"errcode":"M_FORBIDDEN","error":"No"}"#))
    defer { server.stop() }
    let (repository, details) = try await signedIn()

    await #expect(throws: RoomRolesError.refused) {
      _ = try await details.applyRoles([Self.change], roomId: Self.roomId)
    }

    try await repository.logout()
  }
}
