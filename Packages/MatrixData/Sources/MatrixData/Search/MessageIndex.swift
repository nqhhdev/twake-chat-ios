import Domain
import Foundation
import SQLite3

public actor MessageIndex {
  struct Location: Sendable, Equatable {
    let userId: String
    let url: URL
  }

  struct Entry: Sendable, Equatable {
    let eventId: String
    let roomId: String
    let senderId: String
    let senderName: String
    let date: Date
    let text: String
  }

  enum RoomState: Sendable {
    case joined, left, unknown
  }

  static let searchLimit = 50
  static let rowLimit = 50_000
  static let byteLimit = 100_000_000
  static let maintenanceInterval = 1000
  static let version = 1

  private let location: @Sendable () async -> Location?
  private let roomState: @Sendable (String) async -> RoomState
  private let knownRooms: @Sendable () async -> Set<String>?
  private let rowLimit: Int
  private let byteLimit: Int
  private var database: IndexDatabase?
  private var openedAt: Location?
  private var unscrubbed = false
  private var writtenSinceMaintenance = 0
  private var removals = 0
  private var removedAt: [String: Int] = [:]
  private var awaitingRoomList = false
  private var sweep: Task<Void, Never>?

  public init(authentication: MatrixAuthenticationRepository) {
    location = {
      guard let client = await authentication.clientProxy, let userId = try? client.userId else {
        return nil
      }
      return Location(userId: userId, url: authentication.messageIndexURL)
    }
    roomState = { await Self.roomState(roomId: $0, authentication: authentication) }
    knownRooms = { await authentication.clientProxy?.roomIdsOnceLoaded() }
    rowLimit = Self.rowLimit
    byteLimit = Self.byteLimit
  }

  init(
    location: @escaping @Sendable () async -> Location?,
    roomState: @escaping @Sendable (String) async -> RoomState = { _ in .unknown },
    knownRooms: @escaping @Sendable () async -> Set<String>? = { nil },
    rowLimit: Int = MessageIndex.rowLimit, byteLimit: Int = MessageIndex.byteLimit
  ) {
    self.location = location
    self.roomState = roomState
    self.knownRooms = knownRooms
    self.rowLimit = rowLimit
    self.byteLimit = byteLimit
  }

  @discardableResult
  func record(_ entries: [Entry]) async -> Bool {
    guard !entries.isEmpty else { return true }
    let start = removals
    let states = await states(of: entries.map(\.roomId))
    guard let database = await open() else { return false }
    let writable = Set(states.keys.filter { allows($0, state: states[$0], since: start) })
    let kept = entries.filter { writable.contains($0.roomId) }
    return perform {
      let edited = try database.transaction {
        var edited = false
        for entry in kept {
          if try !database.rows(
            "SELECT 1 FROM message WHERE event_id = ? AND body <> ?",
            [.text(entry.eventId), .text(entry.text)], map: { _ in () }
          ).isEmpty {
            edited = true
          }
          writtenSinceMaintenance += try database.run(
            Self.upsert,
            [
              .text(entry.eventId), .text(entry.roomId), .text(entry.senderId),
              .text(entry.senderName), .real(entry.date.timeIntervalSince1970), .text(entry.text),
            ])
        }
        return edited
      }
      if edited { scrub() }
      if writtenSinceMaintenance >= Self.maintenanceInterval {
        writtenSinceMaintenance = 0
        try prune(database)
        try database.run("INSERT INTO message_fts(message_fts) VALUES ('optimize')")
        scrub()
      }
    }
  }

  @discardableResult
  func remove(eventIds: [String]) async -> Bool {
    guard !eventIds.isEmpty else { return true }
    return await delete("DELETE FROM message WHERE event_id = ?", eventIds)
  }

  @discardableResult
  func removeRoom(_ roomId: String) async -> Bool {
    removals += 1
    removedAt[roomId] = removals
    return await delete("DELETE FROM message WHERE room_id = ?", [roomId])
  }

  func removeRoomUnlessJoined(_ roomId: String) async {
    if await roomState(roomId) != .joined { await removeRoom(roomId) }
  }

  func purgeLeft(among roomIds: [String]) async {
    for roomId in await leftRooms(among: roomIds) { await removeRoom(roomId) }
  }

  func finishRoomSweep() async {
    await sweep?.value
  }

  func search(_ term: String, roomId: String?, limit: Int = searchLimit) async
    -> [RoomSearchResult]
  {
    guard let match = Self.matchQuery(term), let database = await open() else { return [] }
    var sql = """
      SELECT m.event_id, m.room_id, m.sender_id, m.sender_name, m.ts, m.body
      FROM message_fts JOIN message m ON m.rowid = message_fts.rowid
      WHERE message_fts MATCH ?
      """
    var values: [IndexDatabase.Value] = [.text(match)]
    if let roomId {
      sql += " AND m.room_id = ?"
      values.append(.text(roomId))
    }
    sql += " ORDER BY m.ts DESC LIMIT ?"
    values.append(.integer(limit))
    var results: [RoomSearchResult] = []
    perform {
      results = try database.rows(sql, values) { row in
        RoomSearchResult(
          eventId: IndexDatabase.text(row, 0), senderId: IndexDatabase.text(row, 2),
          senderName: IndexDatabase.text(row, 3),
          date: Date(timeIntervalSince1970: sqlite3_column_double(row, 4)),
          text: IndexDatabase.text(row, 5), roomId: IndexDatabase.text(row, 1))
      }
    }
    let left = await leftRooms(among: results.compactMap(\.roomId))
    guard !left.isEmpty else { return results }
    for roomId in left { await removeRoom(roomId) }
    return results.filter { !left.contains($0.roomId ?? "") }
  }

  func close() {
    if let database, !database.hasMoved { scrub() }
    database = nil
    openedAt = nil
    unscrubbed = false
    writtenSinceMaintenance = 0
  }

  static func matchQuery(_ term: String) -> String? {
    let words = term.split(whereSeparator: { $0.isWhitespace || $0 == "\"" })
      .map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"*" }
    return words.isEmpty ? nil : words.joined(separator: " ")
  }

  static func entries(roomId: String, items: [TimelineItem]) -> (
    entries: [Entry], redacted: [String]
  ) {
    var entries: [Entry] = []
    var redacted: [String] = []
    for item in items {
      guard case .message(let message) = item.kind, let eventId = message.eventId else { continue }
      if message.body == .redacted {
        redacted.append(eventId)
        continue
      }
      if case .unableToDecrypt = message.body { continue }
      guard message.sendState == .sent else { continue }
      guard let text = message.body.plainText,
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else {
        redacted.append(eventId)
        continue
      }
      entries.append(
        Entry(
          eventId: eventId, roomId: roomId, senderId: message.senderId,
          senderName: message.senderName, date: message.date, text: text))
    }
    return (entries, redacted)
  }

  private func open() async -> IndexDatabase? {
    guard let current = await location() else {
      close()
      return nil
    }
    if let database, openedAt == current, !database.hasMoved {
      if unscrubbed { scrub() }
      startRoomSweep()
      return database
    }
    close()
    guard
      FileManager.default.fileExists(
        atPath: current.url.deletingLastPathComponent().path(percentEncoded: false))
    else { return nil }
    let opened: IndexDatabase
    do {
      opened = try Self.prepare(current.url)
    } catch let failure as IndexFailure where failure.isCorruption {
      Self.removeFiles(of: current.url)
      guard let recreated = try? Self.prepare(current.url) else { return nil }
      opened = recreated
    } catch {
      return nil
    }
    database = opened
    openedAt = current
    scrub()
    awaitingRoomList = true
    await purgeLeft(among: indexedRooms())
    startRoomSweep()
    perform {
      try prune(opened)
      scrub()
    }
    return openedAt == current ? database : nil
  }

  private func indexedRooms() -> [String] {
    var roomIds: [String] = []
    perform {
      roomIds =
        try database?.rows("SELECT DISTINCT room_id FROM message") {
          IndexDatabase.text($0, 0)
        } ?? []
    }
    return roomIds
  }

  private func startRoomSweep() {
    guard awaitingRoomList, sweep == nil else { return }
    sweep = Task {
      await purgeUnknownRooms()
      sweep = nil
    }
  }

  private func purgeUnknownRooms() async {
    let location = openedAt
    let indexed = indexedRooms()
    guard let known = await knownRooms(), openedAt == location else { return }
    awaitingRoomList = false
    for roomId in indexed where !known.contains(roomId) {
      await removeRoomUnlessJoined(roomId)
    }
  }

  private func states(of roomIds: [String]) async -> [String: RoomState] {
    var states: [String: RoomState] = [:]
    for roomId in Set(roomIds) { states[roomId] = await roomState(roomId) }
    return states
  }

  private func allows(_ roomId: String, state: RoomState?, since start: Int) -> Bool {
    if state == .left { return false }
    guard let removed = removedAt[roomId] else { return true }
    guard state == .joined, removed <= start else { return false }
    removedAt[roomId] = nil
    return true
  }

  private func leftRooms(among roomIds: [String]) async -> Set<String> {
    let states = await states(of: roomIds)
    return Set(states.keys.filter { states[$0] == .left })
  }

  private func delete(_ sql: String, _ keys: [String]) async -> Bool {
    guard let database = await open() else { return false }
    return perform {
      let removed = try database.transaction {
        try keys.reduce(0) { try $0 + database.run(sql, [.text($1)]) }
      }
      if removed > 0 { scrub() }
    }
  }

  @discardableResult
  private func perform(_ work: () throws -> Void) -> Bool {
    do {
      try work()
      return true
    } catch let failure as IndexFailure where failure.isCorruption {
      let url = openedAt?.url
      database = nil
      close()
      if let url { Self.removeFiles(of: url) }
      return false
    } catch {
      return false
    }
  }

  private func scrub() {
    unscrubbed = !(database?.truncateWriteAheadLog() ?? true)
  }

  private func prune(_ database: IndexDatabase) throws {
    var count = try database.integer("SELECT count(*) FROM message")
    if count > rowLimit {
      try removeOldest(count - rowLimit, from: database)
      count = rowLimit
    }
    while count > 0, try Self.usedBytes(database) > byteLimit {
      let excess = max(1, count / 10)
      try removeOldest(excess, from: database)
      try database.run("INSERT INTO message_fts(message_fts) VALUES ('optimize')")
      count -= excess
    }
  }

  private func removeOldest(_ count: Int, from database: IndexDatabase) throws {
    try database.run(
      "DELETE FROM message WHERE rowid IN (SELECT rowid FROM message ORDER BY ts LIMIT ?)",
      [.integer(count)])
  }

  private static func usedBytes(_ database: IndexDatabase) throws -> Int {
    try database.integer(
      "SELECT (page_count - freelist_count) * page_size "
        + "FROM pragma_page_count(), pragma_freelist_count(), pragma_page_size()")
  }

  private static func prepare(_ url: URL) throws -> IndexDatabase {
    let database = try IndexDatabase(path: url.path(percentEncoded: false))
    database.keepWriteAheadLog()
    try database.execute("PRAGMA secure_delete = ON")
    try database.execute("PRAGMA temp_store = MEMORY")
    try database.execute("PRAGMA journal_mode = WAL")
    try database.execute("PRAGMA synchronous = NORMAL")
    let installed = try database.integer("PRAGMA user_version")
    try database.transaction {
      if installed < version { try database.execute("DROP TRIGGER IF EXISTS message_au") }
      for statement in tables + indexes { try database.execute(statement) }
    }
    if installed < version { try upgrade(database) }
    protect(url)
    return database
  }

  private static func upgrade(_ database: IndexDatabase) throws {
    do {
      try database.execute(
        "INSERT INTO message_fts(message_fts, rank) VALUES ('secure-delete', 1)")
      try database.execute("INSERT INTO message_fts(message_fts) VALUES ('rebuild')")
      try database.execute("VACUUM")
      try database.execute("PRAGMA user_version = \(version)")
    } catch let failure as IndexFailure where !failure.isCorruption {
      return
    }
  }

  private static func files(of url: URL) -> [URL] {
    ["", "-wal", "-shm"].map { URL(filePath: url.path(percentEncoded: false) + $0) }
  }

  private static func removeFiles(of url: URL) {
    for file in files(of: url) { try? FileManager.default.removeItem(at: file) }
  }

  private static func protect(_ url: URL) {
    for var file in files(of: url) {
      try? FileManager.default.setAttributes(
        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
        ofItemAtPath: file.path(percentEncoded: false))
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try? file.setResourceValues(values)
    }
  }

  private static let upsert = """
    INSERT INTO message(event_id, room_id, sender_id, sender_name, ts, body)
    VALUES (?, ?, ?, ?, ?, ?)
    ON CONFLICT(event_id) DO UPDATE SET body = excluded.body, sender_name = excluded.sender_name
    WHERE message.body <> excluded.body OR message.sender_name <> excluded.sender_name
    """

  static let tables = [
    """
    CREATE TABLE IF NOT EXISTS message(
      rowid INTEGER PRIMARY KEY, event_id TEXT NOT NULL UNIQUE, room_id TEXT NOT NULL,
      sender_id TEXT NOT NULL, sender_name TEXT NOT NULL, ts REAL NOT NULL, body TEXT NOT NULL)
    """,
    "CREATE INDEX IF NOT EXISTS message_room ON message(room_id, ts)",
    """
    CREATE VIRTUAL TABLE IF NOT EXISTS message_fts USING fts5(
      body, content = 'message', content_rowid = 'rowid', tokenize = 'unicode61 remove_diacritics 2')
    """,
    """
    CREATE TRIGGER IF NOT EXISTS message_ai AFTER INSERT ON message BEGIN
      INSERT INTO message_fts(rowid, body) VALUES (new.rowid, new.body);
    END
    """,
    """
    CREATE TRIGGER IF NOT EXISTS message_ad AFTER DELETE ON message BEGIN
      INSERT INTO message_fts(message_fts, rowid, body) VALUES ('delete', old.rowid, old.body);
    END
    """,
  ]

  private static let indexes = [
    "CREATE INDEX IF NOT EXISTS message_ts ON message(ts)",
    """
    CREATE TRIGGER IF NOT EXISTS message_au AFTER UPDATE OF body ON message
    WHEN old.body <> new.body BEGIN
      INSERT INTO message_fts(message_fts, rowid, body) VALUES ('delete', old.rowid, old.body);
      INSERT INTO message_fts(rowid, body) VALUES (new.rowid, new.body);
    END
    """,
  ]
}
