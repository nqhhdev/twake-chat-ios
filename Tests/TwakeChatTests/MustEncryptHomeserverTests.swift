import AppShared
import Domain
import Foundation
import Testing

@testable import MatrixData
@testable import TwakeChat

@Suite(.serialized)
@MainActor
struct MustEncryptHomeserverTests {
  private static let roomId = "!news:example.org"
  private static let me = "@alice:example.org"
  private static let peer = "@bob:example.org"

  private let sessionStore: KeychainSessionStore
  private let storeDirectory: URL

  init() throws {
    let group = try #require(
      Bundle.main.object(forInfoDictionaryKey: "KeychainAccessGroup") as? String)
    sessionStore = KeychainSessionStore(
      service: "app.twake.ios.chat.tests.must-encrypt", accessGroup: group)
    try sessionStore.delete()
    storeDirectory = FileManager.default.temporaryDirectory
      .appending(path: "MustEncryptTests-\(UUID().uuidString)", directoryHint: .isDirectory)
  }

  private func cleanUp() {
    try? sessionStore.delete()
    try? FileManager.default.removeItem(at: storeDirectory)
  }

  private var markFile: URL {
    storeDirectory.appending(path: "must-encrypt-rooms.json", directoryHint: .notDirectory)
  }

  private func sync(encrypted: Bool) -> String {
    let event = { (type: String, id: String, key: String, content: String) in
      """
      {"type":"\(type)","event_id":"\(id)","sender":"\(Self.me)","state_key":"\(key)",\
      "origin_server_ts":1,"content":\(content)}
      """
    }
    var state = [event("m.room.create", "$create", "", #"{"room_version":"11"}"#)]
    state += [Self.me, Self.peer].map {
      event("m.room.member", "$join\($0)", $0, #"{"membership":"join"}"#)
    }
    if encrypted {
      state.append(
        event("m.room.encryption", "$encryption", "", #"{"algorithm":"m.megolm.v1.aes-sha2"}"#))
    }
    return """
      {"pos":"1","lists":{"all_rooms":{"count":1}},"extensions":{},"rooms":{"\(Self.roomId)":{\
      "initial":true,"joined_count":2,"invited_count":0,"bump_stamp":1,\
      "required_state":[\(state.joined(separator: ","))],"timeline":[]}}}
      """
  }

  private func members() -> String {
    let joined = [Self.me, Self.peer].map {
      """
      {"type":"m.room.member","event_id":"$join\($0)","room_id":"\(Self.roomId)","sender":"\($0)",\
      "state_key":"\($0)","origin_server_ts":1,"content":{"membership":"join"}}
      """
    }
    return #"{"chunk":[\#(joined.joined(separator: ","))]}"#
  }

  private func inviteSync() -> String {
    let events = [
      #"{"type":"m.room.create","sender":"\#(Self.peer)","state_key":"","content":{"room_version":"11"}}"#,
      #"{"type":"m.room.member","sender":"\#(Self.peer)","state_key":"\#(Self.me)","content":{"membership":"invite"}}"#,
    ]
    return """
      {"pos":"1","lists":{"all_rooms":{"count":1}},"extensions":{},"rooms":{"\(Self.roomId)":{\
      "initial":true,"bump_stamp":1,"invite_state":[\(events.joined(separator: ","))]}}}
      """
  }

  private func homeserver(encrypted: Bool, syncBody: String? = nil) throws -> FakeHomeserver {
    let state =
      encrypted
      ? (status: "200 OK", body: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#)
      : (status: "404 Not Found", body: #"{"errcode":"M_NOT_FOUND","error":"Not found"}"#)
    let server = try FakeHomeserver(responses: [
      "/sync": (status: "200 OK", body: syncBody ?? sync(encrypted: encrypted)),
      "/createRoom": (status: "200 OK", body: #"{"room_id":"\#(Self.roomId)"}"#),
      "/state/m.room.encryption/": state,
      "/members": (status: "200 OK", body: members()),
      "/leave": (status: "200 OK", body: "{}"),
      "/logout": (status: "200 OK", body: "{}"),
      "/keys/upload": (status: "200 OK", body: #"{"one_time_key_counts":{}}"#),
      "/keys/query": (status: "200 OK", body: #"{"device_keys":{}}"#),
      "/keys/claim": (status: "200 OK", body: #"{"one_time_keys":{}}"#),
    ])
    try sessionStore.save(
      StoredSession(
        userId: Self.me, deviceId: "DEVICE", homeserverURL: server.url,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native"))
    return server
  }

  private func signedIn() async throws -> MatrixAuthenticationRepository {
    let repository = MatrixAuthenticationRepository.forTests(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: "tests")
    _ = try #require(try await repository.restoreSession())
    return repository
  }

  private func createBroadcast(_ repository: MatrixAuthenticationRepository) async throws {
    let people = PeopleProxy(
      authentication: repository,
      capabilities: ServerCapabilitiesProxy(
        authentication: repository, build: BuildServices.from(.main)))
    let roomId = try await people.createBroadcast(
      BroadcastDraft(name: "News", access: .invitation), inviting: [Self.peer])
    #expect(roomId == Self.roomId)
  }

  private func synced(_ repository: MatrixAuthenticationRepository) async throws {
    let client = try #require(await repository.clientProxy)
    _ = try await client.startSync()
    try await client.waitForJoinedRoom(id: Self.roomId)
  }

  @Test
  func aRoomThatDoesNotReadEncryptedTakesNothingAlsoAfterARestart() async throws {
    defer { cleanUp() }
    let server = try homeserver(encrypted: false)
    defer { server.stop() }
    try await createBroadcast(try await signedIn())

    let repository = try await signedIn()
    try await synced(repository)
    let timeline = TimelineProxy(
      roomId: Self.roomId, authentication: repository, openLimit: TestLimits.slowRunner)
    _ = try await timeline.open()

    await #expect(throws: TimelineError.notEncrypted) { try await timeline.send(text: "Hi") }
    await #expect(throws: TimelineError.notEncrypted) { try await timeline.send(emote: "waves") }
    await #expect(throws: TimelineError.notEncrypted) {
      try await timeline.reply(text: "Hi", to: "$event")
    }
    await #expect(throws: TimelineError.notEncrypted) {
      try await timeline.edit(eventId: "$event", content: .text("Hi"))
    }
    await #expect(throws: TimelineError.notEncrypted) {
      try await timeline.toggleReaction("👍", on: "$event")
    }
    await #expect(throws: TimelineError.notEncrypted) {
      try await timeline.forward(
        ForwardContent(eventType: "m.room.message", json: Data("{}".utf8)), to: Self.roomId)
    }
    let file = storeDirectory.appending(path: "note.txt", directoryHint: .notDirectory)
    try Data("note".utf8).write(to: file)
    await #expect(throws: TimelineError.notEncrypted) {
      try await timeline.sendAttachment(
        OutgoingAttachment(kind: .file, fileURL: file, mimeType: "text/plain", size: 4),
        progress: { _ in })
    }
    await #expect(throws: NotificationActionError.notEncrypted) {
      try await NotificationActionProxy(authentication: repository)
        .reply(text: "Hi", roomId: Self.roomId, threadId: nil, eventId: "$event")
    }
    #expect(await repository.allowsSending(roomId: Self.roomId) == false)
    #expect(!server.requests.contains { $0.contains("/send/") || $0.contains("/upload/") })
    await timeline.close()
    try await repository.logout()
  }

  @Test
  func anEncryptedRoomTakesMessagesAndKeepsItsMark() async throws {
    defer { cleanUp() }
    let server = try homeserver(encrypted: true)
    defer { server.stop() }
    let repository = try await signedIn()
    try await createBroadcast(repository)
    #expect(try String(contentsOf: markFile, encoding: .utf8).contains("news"))
    try await synced(repository)

    try? await NotificationActionProxy(authentication: repository)
      .reply(text: "Hi", roomId: Self.roomId, threadId: nil, eventId: "$event")

    await server.waitUntil { $0.contains { $0.contains("/send/m.room.encrypted/") } }
    #expect(!server.requests.contains { $0.contains("/send/m.room.message/") })
    #expect(try String(contentsOf: markFile, encoding: .utf8).contains("news"))
    try await repository.logout()
  }

  @Test
  func leavingTheRoomDropsItsMark() async throws {
    defer { cleanUp() }
    let server = try homeserver(encrypted: false)
    defer { server.stop() }
    let repository = try await signedIn()
    try await createBroadcast(repository)
    try await synced(repository)

    try await RoomListProxy(authentication: repository).leave(roomId: Self.roomId)

    #expect(try String(contentsOf: markFile, encoding: .utf8) == "[]")
    try await repository.logout()
  }

  @Test
  func signingOutDropsTheMarks() async throws {
    defer { cleanUp() }
    let server = try homeserver(encrypted: false)
    defer { server.stop() }
    let repository = try await signedIn()
    try await createBroadcast(repository)
    #expect(FileManager.default.fileExists(atPath: markFile.path(percentEncoded: false)))

    try await repository.logout()

    #expect(!FileManager.default.fileExists(atPath: markFile.path(percentEncoded: false)))
  }

  @Test
  func logOutWithKeysThatAreNotBackedUpKeepsTheStoreAndSync() async throws {
    defer { cleanUp() }
    let server = try homeserver(encrypted: true)
    defer { server.stop() }
    let repository = try await signedIn()
    try await synced(repository)

    #expect(await repository.saveMessageKeys() == false)

    let syncs = server.requests.filter { $0.contains("/sync") }.count
    await server.waitUntil { $0.filter { $0.contains("/sync") }.count > syncs }
    #expect(!server.requests.contains { $0.hasSuffix("/logout") })
    #expect(FileManager.default.fileExists(atPath: storeDirectory.path))
    #expect(try sessionStore.load() != nil)

    try await repository.logoutWithoutSavingKeys()

    #expect(server.requests.contains { $0.hasSuffix("/logout") })
    #expect(!FileManager.default.fileExists(atPath: storeDirectory.path))
    #expect(try sessionStore.load() == nil)
  }

  @Test
  func logOutWithoutEncryptedRoomsHasNoKeysToAskAbout() async throws {
    defer { cleanUp() }
    let server = try homeserver(encrypted: false)
    defer { server.stop() }
    let repository = try await signedIn()
    try await synced(repository)

    #expect(await repository.saveMessageKeys())
    try await repository.logout()
  }

  @Test(.timeLimit(.minutes(3)))
  func logOutWithOnlyAnInviteHasNoKeysToAskAbout() async throws {
    defer { cleanUp() }
    let server = try homeserver(encrypted: false, syncBody: inviteSync())
    defer { server.stop() }
    let repository = try await signedIn()
    let roomList = RoomListProxy(authentication: repository)
    for await rooms in try await roomList.start() where rooms.contains(where: \.isInvite) {
      break
    }

    #expect(await repository.saveMessageKeys())

    await roomList.stop()
    try await repository.logout()
  }

  @Test(arguments: [true, false])
  func aKeyUploadThatDoesNotFinishKeepsTheStoreAndSync(fails: Bool) async throws {
    defer { cleanUp() }
    let server = try homeserver(encrypted: false)
    defer { server.stop() }
    let repository = try await signedIn()
    try await synced(repository)
    let client = try #require(await repository.clientProxy)
    let clock = SteppingClock()
    client.roomKeyUploadOverride.withLock {
      $0 = RoomKeyUpload(
        isEnabled: { true },
        wait: { _ in
          if fails { throw CancellationError() }
          try await Task.sleep(for: TestLimits.slowRunner)
        },
        clock: clock)
    }

    #expect(await repository.saveMessageKeys() == false)

    if !fails {
      #expect(clock.sleeps.reduce(.zero, +) == ClientProxy.backupStallLimit)
    }
    let syncs = server.requests.filter { $0.contains("/sync") }.count
    await server.waitUntil { $0.filter { $0.contains("/sync") }.count > syncs }
    #expect(!server.requests.contains { $0.hasSuffix("/logout") })
    #expect(FileManager.default.fileExists(atPath: storeDirectory.path))
    #expect(try sessionStore.load() != nil)
    try await repository.logoutWithoutSavingKeys()
  }
}
