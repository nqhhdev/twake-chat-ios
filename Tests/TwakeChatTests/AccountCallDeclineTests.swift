import AppShared
import DomainTestSupport
import Foundation
import Testing

@testable import MatrixData

@Suite(.serialized)
struct AccountCallDeclineTests {
  private let sessionStore: KeychainSessionStore
  private let storeDirectory: URL
  private let roomId = "!call:example.org"
  private let eventId = "$ring"
  private let ringSentAt = Int(Date().timeIntervalSince1970 * 1000)

  init() throws {
    let group = try #require(
      Bundle.main.object(forInfoDictionaryKey: "KeychainAccessGroup") as? String)
    sessionStore = KeychainSessionStore(
      service: "app.twake.ios.chat.tests.account-call-decline", accessGroup: group,
      items: InMemoryKeychainItems())
    try sessionStore.delete()
    storeDirectory = FileManager.default.temporaryDirectory
      .appending(path: "AccountCallDeclineTests-\(UUID().uuidString)", directoryHint: .isDirectory)
  }

  private func cleanUp() {
    try? sessionStore.delete()
    try? FileManager.default.removeItem(at: storeDirectory)
  }

  private func signIn(to server: FakeHomeserver) throws {
    let data = storeDirectory.appending(path: "data", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    try Data("x".utf8).write(to: data.appending(path: "file"))
    try sessionStore.save(
      StoredSession(
        userId: "@alice:example.org", deviceId: "DEVICE", homeserverURL: server.url,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native"))
  }

  private func decliner(
    released: WeakClient = WeakClient(), roomTimeout: Duration = .seconds(86400)
  ) -> AccountCallDecliner {
    AccountCallDecliner(
      locate: { [sessionStore, storeDirectory] _ in
        AccountCallDecliner.SessionLocation(
          storeDirectory: storeDirectory, sessionStore: sessionStore)
      }, released: { released.keep($0) }, requestTimeout: 86400, roomTimeout: roomTimeout,
      clientRequestTimeout: TestLimits.slowRunner)
  }

  private var sync: String {
    """
    {"pos":"1","lists":{},"rooms":{"\(roomId)":{"name":"Call","initial":true,"required_state":[\
    {"type":"m.room.create","state_key":"","sender":"@alice:example.org","event_id":"$create",\
    "origin_server_ts":1,"content":{"room_version":"10"}},\
    {"type":"m.room.member","state_key":"@alice:example.org","sender":"@alice:example.org",\
    "event_id":"$join","origin_server_ts":1,"content":{"membership":"join"}}],\
    "timeline":[],"heroes":[],"joined_count":1,"invited_count":0,"prev_batch":"p"}},\
    "extensions":{}}
    """
  }

  @Test
  func decliningAnotherSlotSendsTheReferenceDeclineAndReleasesItsClient() async throws {
    defer { cleanUp() }
    let notEncrypted = (
      status: "404 Not Found", body: #"{"errcode":"M_NOT_FOUND","error":"No such state"}"#
    )
    let server = try FakeHomeserver(responses: [
      "/sync": (status: "200 OK", body: sync),
      "/state/m.room.encryption": notEncrypted,
      "/state/m.room.encryption/": notEncrypted,
    ])
    defer { server.stop() }
    try signIn(to: server)
    let released = WeakClient()

    await decliner(released: released).decline(
      roomId: roomId, eventId: eventId, accountSlot: "b")

    let sent = server.requests.filter {
      $0.hasPrefix("PUT ") && $0.contains("/send/org.matrix.msc4310.rtc.decline/")
    }
    #expect(Set(sent).count == 1, "requests: \(server.requests)")
    let body = server.body(containing: "org.matrix.msc4310.rtc.decline")
    let relates = body?["m.relates_to"] as? [String: Any]
    #expect(relates?["rel_type"] as? String == "m.reference")
    #expect(relates?["event_id"] as? String == eventId)
    await waitUntil { !released.isAlive }
    #expect(released.wasKept)
    #expect(!released.isAlive)
  }

  @Test
  func aRingForARoomThatNoSyncBringsStopsWaiting() async throws {
    defer { cleanUp() }
    let server = try FakeHomeserver(responses: ["/sync": (status: "200 OK", body: sync)])
    defer { server.stop() }
    try signIn(to: server)
    let released = WeakClient()

    await decliner(released: released, roomTimeout: .seconds(1)).decline(
      roomId: "!elsewhere:example.org", eventId: eventId, accountSlot: "b")

    #expect(!server.requests.contains { $0.contains("/send/") }, "requests: \(server.requests)")
    #expect(released.wasKept)
  }

  @Test
  func aSignedOutAccountDeclinesNothingAndGetsNoStore() async throws {
    defer { cleanUp() }

    await decliner().decline(roomId: roomId, eventId: eventId, accountSlot: "b")

    #expect(!FileManager.default.fileExists(atPath: storeDirectory.path(percentEncoded: false)))
  }

  @Test
  func anAccountWithoutItsStoreDeclinesNothingAndGetsNoStore() async throws {
    defer { cleanUp() }
    let server = try FakeHomeserver()
    defer { server.stop() }
    try signIn(to: server)
    try FileManager.default.removeItem(at: storeDirectory)

    await decliner().decline(roomId: roomId, eventId: eventId, accountSlot: "b")

    #expect(server.requests.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: storeDirectory.path(percentEncoded: false)))
  }

  enum Elsewhere: CaseIterable {
    case answered, declined, nothing, onThisDevice
  }

  @Test(arguments: Elsewhere.allCases)
  func anExpiredRingIsReadFromTheServer(_ elsewhere: Elsewhere) async throws {
    defer { cleanUp() }
    let device = elsewhere == .onThisDevice ? "DEVICE" : "OTHER"
    let member = """
      [{"type":"org.matrix.msc3401.call.member","sender":"@alice:example.org",\
      "origin_server_ts":\(ringSentAt),"content":{"device_id":"\(device)"}}]
      """
    let joined = elsewhere == .answered || elsewhere == .onThisDevice
    let related =
      elsewhere == .declined ? #"[{"sender":"@alice:example.org"}]"# : "[]"
    let server = try FakeHomeserver(responses: [
      "/event/$ring": (status: "200 OK", body: #"{"origin_server_ts":\#(ringSentAt)}"#),
      "/event/%24ring": (status: "200 OK", body: #"{"origin_server_ts":\#(ringSentAt)}"#),
      "/state": (status: "200 OK", body: joined ? member : "[]"),
      "/m.reference": (status: "200 OK", body: #"{"chunk":\#(related)}"#),
    ])
    defer { server.stop() }
    try signIn(to: server)

    let ended = await decliner().endedElsewhere(
      roomId: roomId, eventId: eventId, accountSlot: "b")

    #expect(ended == (elsewhere == .answered || elsewhere == .declined), "\(server.requests)")
  }
}

private final class WeakClient: @unchecked Sendable {
  private let lock = NSLock()
  private weak var client: ClientProxy?
  private var kept = false

  func keep(_ client: ClientProxy) {
    lock.withLock {
      self.client = client
      kept = true
    }
  }

  var isAlive: Bool { lock.withLock { client != nil } }
  var wasKept: Bool { lock.withLock { kept } }
}
