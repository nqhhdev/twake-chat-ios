import Domain
import Foundation
import SQLite3
import Testing

@testable import AppShared
@testable import MatrixData

struct MessageIndexStorageTests {
  private let secret = "zqxvkjsecret"

  private func folder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(
      path: "message-index-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func database() throws -> URL {
    try folder().appending(path: "index.sqlite3")
  }

  private func entry(
    _ id: String, _ text: String, room: String = "!a", sender: String = "Bob",
    at seconds: Double = 0
  ) -> MessageIndex.Entry {
    MessageIndex.Entry(
      eventId: id, roomId: room, senderId: "@bob:example.org", senderName: sender,
      date: Date(timeIntervalSince1970: seconds), text: text)
  }

  private func makeIndex(
    at url: URL, rowLimit: Int = MessageIndex.rowLimit, byteLimit: Int = MessageIndex.byteLimit,
    leftRooms: IndexLeftRooms = IndexLeftRooms(),
    knownRooms: @escaping @Sendable () async -> Set<String>? = { nil }
  ) -> MessageIndex {
    MessageIndex(
      location: { MessageIndex.Location(userId: "@me:example.org", url: url) },
      roomState: { leftRooms.state(of: $0) }, knownRooms: knownRooms,
      rowLimit: rowLimit, byteLimit: byteLimit)
  }

  private func files(of url: URL) -> [URL] {
    ["", "-wal", "-shm"].map { URL(filePath: url.path(percentEncoded: false) + $0) }
  }

  private func holds(_ text: String, in url: URL) -> Bool {
    files(of: url).contains { file in
      (try? Data(contentsOf: file))?.range(of: Data(text.utf8)) != nil
    }
  }

  private func padding(_ count: Int = 200) async -> [MessageIndex.Entry] {
    (0..<count).map { entry("$p\($0)", "ordinary padding message number \($0)", at: Double($0)) }
  }

  @discardableResult
  private func sql(_ statements: [String], at url: URL) -> [String] {
    var database: OpaquePointer?
    sqlite3_open(url.path(percentEncoded: false), &database)
    defer { sqlite3_close(database) }
    var rows: [String] = []
    for text in statements {
      var statement: OpaquePointer?
      guard sqlite3_prepare_v2(database, text, -1, &statement, nil) == SQLITE_OK else {
        Issue.record("statement did not prepare")
        continue
      }
      while sqlite3_step(statement) == SQLITE_ROW {
        rows.append(sqlite3_column_text(statement, 0).map { String(cString: $0) } ?? "")
      }
      sqlite3_finalize(statement)
    }
    return rows
  }

  @Test func theIndexUsesWriteAheadLoggingAndIsKeptOutOfBackups() async throws {
    let url = try database()
    let index = makeIndex(at: url)
    await index.record([entry("$1", "hello")])
    #expect(sql(["PRAGMA journal_mode"], at: url) == ["wal"])
    for file in files(of: url) {
      #expect(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
      let values = try file.resourceValues(forKeys: [.isExcludedFromBackupKey])
      #expect(values.isExcludedFromBackup == true)
    }
    await index.close()
    for file in files(of: url) {
      let values = try file.resourceValues(forKeys: [.isExcludedFromBackupKey])
      #expect(values.isExcludedFromBackup == true)
    }
  }

  @Test(arguments: ["redaction", "edit", "leave"])
  func removedTextIsGoneFromEveryFile(by change: String) async throws {
    let url = try database()
    let index = makeIndex(at: url)
    await index.record(await padding())
    await index.record([entry("$s", "meet at \(secret) tonight", room: "!secret", at: 1000)])
    await index.record(await padding(20))
    #expect(holds(secret, in: url))
    switch change {
    case "redaction": await index.remove(eventIds: ["$s"])
    case "edit": await index.record([entry("$s", "never mind", room: "!secret", at: 1000)])
    default: await index.removeRoom("!secret")
    }
    #expect(!holds(secret, in: url))
    #expect(await index.search(secret, roomId: nil).isEmpty)
    #expect(await index.search("padding", roomId: nil).count == MessageIndex.searchLimit)
    await index.close()
    #expect(!holds(secret, in: url))
  }

  @Test func aRoomLeftElsewhereIsPurgedAndNotIndexedAgain() async throws {
    let url = try database()
    let rooms = IndexLeftRooms()
    let index = makeIndex(at: url, leftRooms: rooms)
    await index.record([entry("$s", secret, room: "!gone"), entry("$k", "kept words")])
    rooms.leave("!gone")
    #expect(await index.search(secret, roomId: nil).isEmpty)
    #expect(!holds(secret, in: url))
    await index.record([entry("$t", secret, room: "!gone")])
    #expect(!holds(secret, in: url))
    #expect(await index.search("kept", roomId: nil).count == 1)
  }

  @Test func openingPurgesRoomsLeftWhileTheAppWasClosed() async throws {
    let url = try database()
    let first = makeIndex(at: url)
    await first.record([entry("$s", secret, room: "!gone")])
    await first.close()
    let rooms = IndexLeftRooms()
    rooms.leave("!gone")
    let index = makeIndex(at: url, leftRooms: rooms)
    #expect(await index.search("anything", roomId: nil).isEmpty)
    #expect(!holds(secret, in: url))
  }

  @Test func forgettingAChatLeftOnAnotherDeviceRemovesItsText() async throws {
    let url = try database()
    let rooms = IndexLeftRooms()
    let index = makeIndex(at: url, leftRooms: rooms)
    await index.record([entry("$s", secret, room: "!gone")])
    rooms.leave("!gone")
    let repository = MatrixAuthenticationRepository(
      storeDirectory: try folder(),
      sessionStore: KeychainSessionStore(
        service: "app.twake.ios.chat.tests.index", accessGroup: "tests"))
    try await RoomListProxy(authentication: repository, index: index).forget(roomId: "!gone")
    #expect(!holds(secret, in: url))
  }

  @Test func forgettingARoomThatIsJoinedAgainKeepsItsText() async throws {
    let url = try database()
    let index = makeIndex(at: url)
    await index.record([entry("$s", secret, room: "!back")])
    let repository = MatrixAuthenticationRepository(
      storeDirectory: try folder(),
      sessionStore: KeychainSessionStore(
        service: "app.twake.ios.chat.tests.index", accessGroup: "tests"))
    try await RoomListProxy(authentication: repository, index: index).forget(roomId: "!back")
    #expect(await index.search(secret, roomId: nil).count == 1)
  }

  @Test func aRoomJoinedWhileTheRoomListIsFetchedKeepsItsText() async throws {
    let url = try database()
    let first = makeIndex(at: url)
    await first.record([entry("$s", secret, room: "!new")])
    await first.close()
    let index = makeIndex(at: url, knownRooms: { ["!a"] })
    _ = await index.search(secret, roomId: nil)
    await index.finishRoomSweep()
    #expect(await index.search(secret, roomId: nil).count == 1)
  }

  @Test func unknownRoomsArePurgedOnlyOnceTheRoomListIsKnown() async throws {
    let url = try database()
    let first = makeIndex(at: url)
    await first.record([entry("$s", secret, room: "!gone"), entry("$k", "kept words")])
    await first.close()
    let known = IndexKnownRooms()
    let rooms = IndexLeftRooms()
    rooms.lose("!gone")
    let index = makeIndex(at: url, leftRooms: rooms, knownRooms: { known.rooms })
    #expect(await index.search(secret, roomId: nil).count == 1)
    await index.finishRoomSweep()
    #expect(holds(secret, in: url))
    known.rooms = ["!a"]
    _ = await index.search("kept", roomId: nil)
    await index.finishRoomSweep()
    #expect(!holds(secret, in: url))
    #expect(await index.search("kept", roomId: nil).count == 1)
  }

  @Test func theRoomListIsKnownOnlyWhenTheServerAnswers() {
    let body = Data(#"{"joined_rooms":["!b"]}"#.utf8)
    #expect(MessageIndex.knownRooms(local: ["!a"], status: 200, body: body) == ["!a", "!b"])
    #expect(MessageIndex.knownRooms(local: ["!a"], status: 500, body: body) == nil)
    #expect(MessageIndex.knownRooms(local: ["!a"], status: 200, body: Data("{}".utf8)) == nil)
  }

  @Test(arguments: [
    TimelineMessage.Body.image(caption: nil), .image(caption: "  "), .text(" "),
  ])
  func anEditThatLeavesNoTextRemovesTheOldText(_ edited: TimelineMessage.Body) async throws {
    let url = try database()
    let index = makeIndex(at: url)
    let recorder = IndexRecorder(index: index)
    func items(_ body: TimelineMessage.Body) -> [TimelineItem] {
      [
        TimelineItem(
          id: "$s",
          kind: .message(
            TimelineMessage(
              eventId: "$s", senderId: "@bob:example.org", senderName: "Bob", isOwn: false,
              date: Date(timeIntervalSince1970: 1), body: body, sendState: .sent)))
      ]
    }
    await recorder.record(roomId: "!a", items: items(.image(caption: secret)))
    #expect(holds(secret, in: url))
    await recorder.record(roomId: "!a", items: items(edited))
    #expect(!holds(secret, in: url))
  }

  @Test func aRecordInFlightDuringALeaveWritesNothingUntilRejoined() async throws {
    let url = try database()
    let gate = IndexGate()
    let index = MessageIndex(
      location: { MessageIndex.Location(userId: "@me:example.org", url: url) },
      roomState: { _ in
        await gate.pass()
        return .joined
      })
    let inFlight = Task { await index.record([entry("$s", secret)]) }
    await gate.waitForArrival()
    await index.removeRoom("!a")
    await gate.open()
    _ = await inFlight.value
    #expect(!holds(secret, in: url))
    await index.record([entry("$s", secret)])
    #expect(await index.search(secret, roomId: nil).count == 1)
  }

  @Test func aRoomTheRunningClientDropsAsLeftIsPurgedAtOnce() async throws {
    let url = try database()
    let rooms = IndexLeftRooms()
    let index = makeIndex(at: url, leftRooms: rooms)
    await index.record([entry("$s", secret, room: "!gone"), entry("$k", "kept words")])
    rooms.leave("!gone")
    await index.purgeLeft(among: ["!gone", "!a"])
    #expect(!holds(secret, in: url))
    #expect(await index.search("kept", roomId: nil).count == 1)
  }

  @Test func signingOutLeavesNothingBehind() async throws {
    let store = try folder()
    let url = store.appending(path: "index.sqlite3")
    let index = makeIndex(at: url)
    await index.record([entry("$s", secret)])
    try FileManager.default.removeItem(at: store)
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    #expect(await index.search(secret, roomId: nil).isEmpty)
    #expect(!holds(secret, in: url))
  }

  @Test func aFailingInsertRollsBackTheWholeBatch() async throws {
    let url = try database()
    let index = makeIndex(at: url)
    await index.record([entry("$0", "before")])
    sql(
      [
        """
        CREATE TRIGGER refuse BEFORE INSERT ON message WHEN new.event_id = '$bad'
        BEGIN SELECT RAISE(ABORT, 'refused'); END
        """
      ], at: url)
    let recorded = await index.record([entry("$1", "first"), entry("$bad", "second")])
    #expect(!recorded)
    #expect(await index.search("first", roomId: nil).isEmpty)
    #expect(await index.record([entry("$2", "third")]))
    #expect(await index.search("third", roomId: nil).count == 1)
    #expect(await index.search("before", roomId: nil).count == 1)
  }

  @Test func aSenderNameChangeDoesNotTouchTheFullTextTable() async throws {
    let url = try database()
    let index = makeIndex(at: url)
    await index.record([entry("$1", "hello there")])
    let snapshot = ["SELECT group_concat(id || ':' || hex(block)) FROM message_fts_data"]
    let before = sql(snapshot, at: url)
    await index.record([entry("$1", "hello there", sender: "Robert")])
    #expect(sql(snapshot, at: url) == before)
    #expect(await index.search("hello", roomId: nil).map(\.senderName) == ["Robert"])
  }

  @Test func theOldestRowsArePrunedPastTheRowLimit() async throws {
    let url = try database()
    let index = makeIndex(at: url, rowLimit: 100)
    await index.record([entry("$s", secret, at: -1)])
    await index.record(await padding(MessageIndex.maintenanceInterval))
    #expect(sql(["SELECT count(*) FROM message"], at: url) == ["100"])
    #expect(await index.search(secret, roomId: nil).isEmpty)
    #expect(!holds(secret, in: url))
    let newest = await index.search("padding", roomId: nil).first
    #expect(newest?.eventId == "$p\(MessageIndex.maintenanceInterval - 1)")
  }

  @Test func theOldestRowsArePrunedPastTheByteLimit() async throws {
    let url = try database()
    let index = makeIndex(at: url, byteLimit: 300_000)
    await index.record(await padding(3000))
    await index.close()
    #expect(await index.search("padding", roomId: nil).count == MessageIndex.searchLimit)
    let left = Int(sql(["SELECT count(*) FROM message"], at: url).first ?? "") ?? 0
    #expect(left > 0 && left < 3000)
  }

  @Test func anIndexFromAnInstalledBuildIsKeptAndScrubbed() async throws {
    let url = try database()
    var old = Array(MessageIndex.tables)
    old.append(
      """
      CREATE TRIGGER message_au AFTER UPDATE ON message BEGIN
        INSERT INTO message_fts(message_fts, rowid, body) VALUES ('delete', old.rowid, old.body);
        INSERT INTO message_fts(rowid, body) VALUES (new.rowid, new.body);
      END
      """)
    old.append(
      """
      INSERT INTO message(event_id, room_id, sender_id, sender_name, ts, body)
      VALUES ('$k', '!a', '@b:x', 'Bob', 1, 'kept words'),
      ('$s', '!a', '@b:x', 'Bob', 2, '\(secret)')
      """)
    old.append("DELETE FROM message WHERE event_id = '$s'")
    sql(old, at: url)
    #expect(holds(secret, in: url))
    let index = makeIndex(at: url)
    #expect(await index.search("kept", roomId: nil).map(\.eventId) == ["$k"])
    #expect(!holds(secret, in: url))
    #expect(sql(["PRAGMA user_version"], at: url) == ["\(MessageIndex.version)"])
    #expect(
      sql(["SELECT sql FROM sqlite_master WHERE name = 'message_au'"], at: url).first?
        .contains("UPDATE OF body") == true)
  }

  @Test func aCorruptFileIsRecreated() async throws {
    let url = try database()
    try Data(repeating: 0x5A, count: 8192).write(to: url)
    let index = makeIndex(at: url)
    #expect(await index.record([entry("$1", "hello")]))
    #expect(await index.search("hello", roomId: nil).count == 1)
  }

  @Test func damageFoundWhileInUseRecreatesTheFile() async throws {
    let url = try database()
    let index = makeIndex(at: url)
    await index.record(await padding(500))
    await index.close()
    var data = try Data(contentsOf: url)
    data.replaceSubrange(100..<data.count, with: Data(repeating: 0x5A, count: data.count - 100))
    try data.write(to: url)
    _ = await index.search("padding", roomId: nil)
    #expect(await index.record([entry("$1", "hello")]))
    #expect(await index.search("hello", roomId: nil).count == 1)
  }

  @Test func twoConnectionsToOneFileLoseNothing() async throws {
    let url = try database()
    let first = makeIndex(at: url)
    let second = makeIndex(at: url)
    await first.record([entry("$seed", "seed")])
    await second.record([entry("$seed2", "seed")])
    await withTaskGroup(of: Bool.self) { group in
      for number in 0..<100 {
        let index = number.isMultiple(of: 2) ? first : second
        let batch = (0..<10).map { entry("$\(number)-\($0)", "shared words") }
        group.addTask { await index.record(batch) }
      }
      for await recorded in group { #expect(recorded) }
    }
    #expect(sql(["SELECT count(*) FROM message"], at: url) == ["1002"])
  }

  @Test func indexingFiveThousandMessagesStaysFast() async throws {
    let index = makeIndex(at: try database())
    let entries = await padding(5000)
    let clock = ContinuousClock()
    let elapsed = await clock.measure {
      for start in stride(from: 0, to: entries.count, by: 10) {
        await index.record(Array(entries[start..<start + 10]))
      }
    }
    #expect(elapsed < .seconds(60))
  }
}

final class IndexKnownRooms: @unchecked Sendable {
  private let lock = NSLock()
  private var _rooms: Set<String>?

  var rooms: Set<String>? {
    get { lock.withLock { _rooms } }
    set { lock.withLock { _rooms = newValue } }
  }
}

actor IndexGate {
  private var isOpen = false
  private var arrived = false
  private var held: [CheckedContinuation<Void, Never>] = []
  private var arrivals: [CheckedContinuation<Void, Never>] = []

  func pass() async {
    arrived = true
    for arrival in arrivals { arrival.resume() }
    arrivals = []
    if isOpen { return }
    await withCheckedContinuation { held.append($0) }
  }

  func waitForArrival() async {
    if arrived { return }
    await withCheckedContinuation { arrivals.append($0) }
  }

  func open() {
    isOpen = true
    for continuation in held { continuation.resume() }
    held = []
  }
}

final class IndexLeftRooms: @unchecked Sendable {
  private let lock = NSLock()
  private var states: [String: MessageIndex.RoomState] = [:]

  func leave(_ roomId: String) {
    lock.withLock { states[roomId] = .left }
  }

  func lose(_ roomId: String) {
    lock.withLock { states[roomId] = .unknown }
  }

  func state(of roomId: String) -> MessageIndex.RoomState {
    lock.withLock { states[roomId] ?? .joined }
  }
}
