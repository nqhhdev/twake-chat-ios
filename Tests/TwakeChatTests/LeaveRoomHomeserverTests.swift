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

  private func cleanUp() {
    try? sessionStore.delete()
    try? FileManager.default.removeItem(at: storeDirectory)
  }

  private func sync() -> String {
    let event = { (type: String, id: String, content: String) in
      """
      {"type":"\(type)","event_id":"\(id)","sender":"\(Self.me)","origin_server_ts":1,\
      "content":\(content)}
      """
    }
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
    let poll = """
      {"org.matrix.msc3381.poll.start":{"kind":"org.matrix.msc3381.poll.disclosed",\
      "max_selections":1,"question":{"org.matrix.msc1767.text":"Lunch?"},\
      "answers":[{"id":"yes","org.matrix.msc1767.text":"Yes"}]},\
      "org.matrix.msc1767.text":"Lunch?"}
      """
    let timeline = [
      event("m.room.message", "$mine", #"{"msgtype":"m.text","body":"Hello"}"#),
      event("org.matrix.msc3381.poll.start", "$poll", poll),
    ]
    return """
      {"pos":"1","lists":{"all_rooms":{"count":1}},"extensions":{},"rooms":{"\(Self.roomId)":{\
      "initial":true,"joined_count":1,"invited_count":0,"bump_stamp":1,\
      "required_state":[\(required.joined(separator: ","))],\
      "timeline":[\(timeline.joined(separator: ","))]}}}
      """
  }

  private func homeserver(leaveStatus: String = "200 OK") throws -> FakeHomeserver {
    let server = try FakeHomeserver(responses: [
      "/sync": (status: "200 OK", body: sync()),
      "/state/m.room.encryption/": (
        status: "404 Not Found", body: #"{"errcode":"M_NOT_FOUND","error":"Not found"}"#
      ),
      "/leave": (
        status: leaveStatus,
        body: leaveStatus == "200 OK" ? "{}" : #"{"errcode":"M_UNKNOWN","error":"No"}"#
      ),
      "/logout": (status: "200 OK", body: "{}"),
    ])
    try sessionStore.save(
      StoredSession(
        userId: Self.me, deviceId: "DEVICE", homeserverURL: server.url,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native"))
    return server
  }

  private func openedRoom() async throws -> (MatrixAuthenticationRepository, TimelineProxy) {
    let repository = MatrixAuthenticationRepository(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: "tests")
    _ = try #require(try await repository.restoreSession())
    let client = try #require(await repository.clientProxy)
    _ = try await client.startSync()
    _ = try await client.room(id: Self.roomId)
    let timeline = TimelineProxy(roomId: Self.roomId, authentication: repository)
    for await items in try await timeline.open() {
      let shown = items.compactMap { item -> String? in
        if case .message(let message) = item.kind { message.eventId } else { nil }
      }
      if shown.contains("$mine"), shown.contains("$poll") { break }
    }
    await client.enableSendQueues(false)
    return (repository, timeline)
  }

  private func queued(_ rooms: RoomListProxy) async -> LeaveUnsent? {
    await rooms.unsentInRooms([Self.roomId])?[Self.roomId]
  }

  @Test
  func anEditAheadOfTwoMessagesLeavesNothingBehind() async throws {
    defer { cleanUp() }
    let server = try homeserver()
    defer { server.stop() }
    let (repository, timeline) = try await openedRoom()
    try await timeline.edit(eventId: "$mine", text: "Hello again")
    try await timeline.send(text: "One")
    try await timeline.send(text: "Two")
    let rooms = RoomListProxy(authentication: repository)
    #expect(await queued(rooms) == LeaveUnsent(messages: 2, changes: 1))

    try await rooms.leave(roomId: Self.roomId)

    #expect(await queued(rooms) == LeaveUnsent())
    #expect(await isSending(repository) == true)
    await #expect(throws: TimelineError.requestFailed) { try await timeline.send(text: "Late") }
    #expect(!server.requests.contains { $0.contains("/send/") })
    await timeline.close()
    try await repository.logout()
  }

  @Test
  func aReactionAloneIsNotCalledAMessageAndIsDropped() async throws {
    defer { cleanUp() }
    let server = try homeserver()
    defer { server.stop() }
    let (repository, timeline) = try await openedRoom()
    try await timeline.toggleReaction("👍", on: "$mine")
    let rooms = RoomListProxy(authentication: repository)
    #expect(await queued(rooms) == LeaveUnsent(changes: 1))

    try await rooms.leave(roomId: Self.roomId)

    #expect(await queued(rooms) == LeaveUnsent())
    await timeline.close()
    try await repository.logout()
  }

  private func isSending(_ repository: MatrixAuthenticationRepository) async -> Bool? {
    await repository.clientProxy?.isSendQueueEnabled(roomId: Self.roomId)
  }

  @Test
  func aVoteIsNotPromisedAwayAndTheQueueIsOnAgain() async throws {
    defer { cleanUp() }
    let server = try homeserver()
    defer { server.stop() }
    let (repository, timeline) = try await openedRoom()
    try await timeline.vote(["yes"], in: "$poll")
    let rooms = RoomListProxy(authentication: repository)
    #expect(await queued(rooms) == LeaveUnsent(lastingChanges: 1))

    try await rooms.leave(roomId: Self.roomId)

    #expect(await isSending(repository) == true)
    await timeline.close()
    try await repository.logout()
  }

  @Test
  func aFailedLeaveKeepsEverythingAndTheQueueIsOnAgain() async throws {
    defer { cleanUp() }
    let server = try homeserver(leaveStatus: "400 Bad Request")
    defer { server.stop() }
    let (repository, timeline) = try await openedRoom()
    try await timeline.send(text: "One")
    let rooms = RoomListProxy(authentication: repository)

    await #expect(throws: RoomListError.requestFailed) {
      try await rooms.leave(roomId: Self.roomId)
    }

    #expect(await isSending(repository) == true)
    #expect(await queued(rooms) == LeaveUnsent(messages: 1))
    await timeline.close()
    try await repository.logout()
  }

  @Test
  func aReadThatFailsStillLeavesTheQueueOn() async throws {
    defer { cleanUp() }
    let server = try homeserver()
    defer { server.stop() }
    let (repository, timeline) = try await openedRoom()
    try await timeline.send(text: "One")
    let client = try #require(await repository.clientProxy)
    let room = try #require(try client.client.getRoom(roomId: Self.roomId))

    try await RoomLeaving(authentication: repository, queued: { _ in nil }).leave(room)

    #expect(await isSending(repository) == true)
    await timeline.close()
    try await repository.logout()
  }
}
