import AppShared
import Domain
import DomainTestSupport
import Foundation
import Testing
import os

@testable import MatrixData

@Suite(.serialized)
struct MessageIndexWiringTests {
  private static let alice = "@alice:example.org"
  private static let joined = "!a:example.org"
  private static let kicked = "!k:example.org"

  private static func room(_ id: String, _ membership: String, _ stamp: Int, initial: Bool)
    -> String
  {
    let event = """
      {"type":"m.room.member","state_key":"\(alice)","sender":"\(alice)",\
      "event_id":"$m\(stamp)\(id.dropFirst().prefix(1))",\
      "origin_server_ts":\(1_700_000_000_000 + stamp),"content":{"membership":"\(membership)"}}
      """
    return """
      "\(id)":{"initial":\(initial),"bump_stamp":\(stamp),"required_state":[\(event)],\
      "timeline":[\(event)],"num_live":0,"joined_count":1}
      """
  }

  private static func sync(_ position: Int, count: Int, rooms: [String]) -> String {
    """
    {"pos":"\(position)","lists":{"all_rooms":{"count":\(count)}},\
    "rooms":{\(rooms.joined(separator: ","))},"extensions":{}}
    """
  }

  @Test(.timeLimit(.minutes(2)))
  func aKickedRoomIsPurgedAndAJoinedOneIsKept() async throws {
    let group = try #require(
      Bundle.main.object(forInfoDictionaryKey: "KeychainAccessGroup") as? String)
    let sessionStore = KeychainSessionStore(
      service: "app.twake.ios.chat.tests.index-wiring", accessGroup: group)
    try sessionStore.delete()
    let directory = FileManager.default.temporaryDirectory.appending(
      path: "IndexWiring-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer {
      try? sessionStore.delete()
      try? FileManager.default.removeItem(at: directory)
    }
    let first = Self.sync(
      1, count: 2,
      rooms: [
        Self.room(Self.joined, "join", 2, initial: true),
        Self.room(Self.kicked, "join", 1, initial: true),
      ])
    let server = try FakeHomeserver(responses: [
      "/logout": (status: "200 OK", body: "{}"), "/sync": (status: "200 OK", body: first),
      "/joined_rooms": (
        status: "200 OK",
        body: #"{"joined_rooms":["\#(Self.joined)","\#(Self.kicked)"]}"#
      ),
    ])
    defer { server.stop() }
    try sessionStore.save(
      StoredSession(
        userId: Self.alice, deviceId: "DEVICE", homeserverURL: server.url, accessToken: "token",
        refreshToken: nil, slidingSyncVersion: "native"))
    let repository = MatrixAuthenticationRepository(
      storeDirectory: directory, sessionStore: sessionStore, lockHolderName: "tests")
    _ = try #require(try await repository.restoreSession())
    let index = MessageIndex(authentication: repository)
    let url = repository.messageIndexURL
    func holds(_ text: String) -> Bool {
      ["", "-wal", "-shm"].contains { suffix in
        let file = URL(filePath: url.path(percentEncoded: false) + suffix)
        return (try? Data(contentsOf: file))?.range(of: Data(text.utf8)) != nil
      }
    }
    func entry(_ id: String, _ room: String, _ text: String) -> MessageIndex.Entry {
      MessageIndex.Entry(
        eventId: id, roomId: room, senderId: "@bob:example.org", senderName: "Bob", date: Date(),
        text: text)
    }
    await index.record([
      entry("$1", Self.joined, "zqjoinedsecret"), entry("$2", Self.kicked, "zqkickedsecret"),
      entry("$3", "!u:example.org", "zqunknownsecret"),
    ])
    await index.finishRoomSweep()

    let list = RoomListProxy(authentication: repository, index: index)
    let rooms = try await list.start()
    let listed = OSAllocatedUnfairLock(initialState: Set<String>())
    let watching = Task {
      for await next in rooms { listed.withLock { $0 = Set(next.map(\.id)) } }
    }
    defer { watching.cancel() }
    await waitUntil { listed.withLock { $0 } == [Self.joined, Self.kicked] }
    for _ in 0..<300 where holds("zqunknownsecret") {
      _ = await index.search("nothing", roomId: nil)
      await index.finishRoomSweep()
      try await Task.sleep(for: .milliseconds(100))
    }
    #expect(!holds("zqunknownsecret"))
    #expect(holds("zqjoinedsecret"))
    #expect(holds("zqkickedsecret"))

    server.answer(
      pathEndingWith: "/sync",
      with: Self.sync(2, count: 1, rooms: [Self.room(Self.kicked, "leave", 3, initial: false)]))
    await waitUntil { !listed.withLock { $0.contains(Self.kicked) } }
    for _ in 0..<300 where holds("zqkickedsecret") {
      try await Task.sleep(for: .milliseconds(100))
    }
    #expect(!holds("zqkickedsecret"))
    #expect(holds("zqjoinedsecret"))

    server.answer(pathEndingWith: "/sync", with: Self.sync(3, count: 0, rooms: []))
    try await Task.sleep(for: .seconds(1))
    await list.stop()
    _ = try await list.start()
    try await Task.sleep(for: .seconds(1))
    #expect(holds("zqjoinedsecret"))
    await list.stop()
    try await repository.logout()
  }
}
