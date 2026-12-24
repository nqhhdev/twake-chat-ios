import Foundation
import SQLite3

struct IndexFailure: Error {
  let code: Int32

  var isCorruption: Bool {
    let primary = code & 0xFF
    return primary == SQLITE_CORRUPT || primary == SQLITE_NOTADB
  }
}

final class IndexDatabase {
  enum Value {
    case text(String)
    case real(Double)
    case integer(Int)
  }

  private let handle: OpaquePointer
  private var statements: [String: OpaquePointer] = [:]

  init(path: String) throws {
    var opened: OpaquePointer?
    let flags =
      SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
      | SQLITE_OPEN_FILEPROTECTION_COMPLETEUNTILFIRSTUSERAUTHENTICATION
    let code = sqlite3_open_v2(path, &opened, flags, nil)
    guard code == SQLITE_OK, let opened else {
      sqlite3_close_v2(opened)
      throw IndexFailure(code: code)
    }
    handle = opened
    sqlite3_busy_timeout(opened, 5000)
  }

  deinit {
    for statement in statements.values { sqlite3_finalize(statement) }
    sqlite3_close_v2(handle)
  }

  var hasMoved: Bool {
    var moved: Int32 = 0
    let code = sqlite3_file_control(handle, "main", SQLITE_FCNTL_HAS_MOVED, &moved)
    return code != SQLITE_OK || moved != 0
  }

  func keepWriteAheadLog() {
    var persist: Int32 = 1
    sqlite3_file_control(handle, "main", SQLITE_FCNTL_PERSIST_WAL, &persist)
  }

  func truncateWriteAheadLog() -> Bool {
    sqlite3_wal_checkpoint_v2(handle, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil) == SQLITE_OK
  }

  func execute(_ sql: String) throws {
    let code = sqlite3_exec(handle, sql, nil, nil, nil)
    guard code == SQLITE_OK else { throw IndexFailure(code: code) }
  }

  @discardableResult
  func run(_ sql: String, _ values: [Value] = []) throws -> Int {
    _ = try rows(sql, values) { _ in () }
    return Int(sqlite3_changes(handle))
  }

  func rows<Row>(_ sql: String, _ values: [Value] = [], map: (OpaquePointer) -> Row) throws -> [Row]
  {
    let statement = try prepared(sql)
    defer {
      sqlite3_reset(statement)
      sqlite3_clear_bindings(statement)
    }
    try bind(values, to: statement)
    var result: [Row] = []
    while true {
      let code = sqlite3_step(statement)
      if code == SQLITE_DONE { return result }
      guard code == SQLITE_ROW else { throw IndexFailure(code: code) }
      result.append(map(statement))
    }
  }

  func integer(_ sql: String) throws -> Int {
    try rows(sql) { Int(sqlite3_column_int64($0, 0)) }.first ?? 0
  }

  func transaction<Result>(_ work: () throws -> Result) throws -> Result {
    try execute("BEGIN IMMEDIATE")
    do {
      let result = try work()
      try execute("COMMIT")
      return result
    } catch {
      try? execute("ROLLBACK")
      throw error
    }
  }

  static func text(_ statement: OpaquePointer, _ index: Int32) -> String {
    sqlite3_column_text(statement, index).map { String(cString: $0) } ?? ""
  }

  private func prepared(_ sql: String) throws -> OpaquePointer {
    if let statement = statements[sql] { return statement }
    var statement: OpaquePointer?
    let code = sqlite3_prepare_v3(
      handle, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &statement, nil)
    guard code == SQLITE_OK, let statement else { throw IndexFailure(code: code) }
    statements[sql] = statement
    return statement
  }

  private func bind(_ values: [Value], to statement: OpaquePointer) throws {
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    for (offset, value) in values.enumerated() {
      let index = Int32(offset + 1)
      let code =
        switch value {
        case .text(let text): sqlite3_bind_text(statement, index, text, -1, transient)
        case .real(let number): sqlite3_bind_double(statement, index, number)
        case .integer(let number): sqlite3_bind_int64(statement, index, Int64(number))
        }
      guard code == SQLITE_OK else { throw IndexFailure(code: code) }
    }
  }
}
