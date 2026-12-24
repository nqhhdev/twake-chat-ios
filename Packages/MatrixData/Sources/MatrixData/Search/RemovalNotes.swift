import Foundation

struct RemovalNotes {
  struct Pending: Equatable {
    var eventIds: [String] = []
    var roomIds: [String] = []

    var isEmpty: Bool { eventIds.isEmpty && roomIds.isEmpty }
  }

  static let capacity = 65_536

  let url: URL

  init(beside index: URL) {
    url = URL(filePath: index.path(percentEncoded: false) + "-removals")
  }

  func allocate() {
    let path = url.path(percentEncoded: false)
    guard let data = contents(), data.count < Self.capacity else { return }
    if !FileManager.default.fileExists(atPath: path) {
      FileManager.default.createFile(atPath: path, contents: nil)
    }
    _ = write(Self.lines(in: data))
  }

  func pending() -> Pending? {
    guard let data = contents() else { return nil }
    var pending = Pending()
    for line in Self.lines(in: data) {
      if line.first == "e" { pending.eventIds.append(String(line.dropFirst())) }
      if line.first == "r" { pending.roomIds.append(String(line.dropFirst())) }
    }
    return pending
  }

  func add(_ new: Pending) -> Bool {
    guard !new.isEmpty else { return true }
    guard let data = contents() else { return false }
    var lines = Self.lines(in: data)
    var noted = Set(lines)
    for line in new.eventIds.map({ "e" + $0 }) + new.roomIds.map({ "r" + $0 })
    where noted.insert(line[...]).inserted {
      lines.append(line[...])
    }
    return write(lines)
  }

  func clear() -> Bool {
    write([])
  }

  private func contents() -> Data? {
    guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
      return Data()
    }
    return try? Data(contentsOf: url)
  }

  private static func lines(in data: Data) -> [Substring] {
    let text = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
    return Array(text.split(separator: "\n", omittingEmptySubsequences: false).dropLast())
  }

  private func write(_ lines: [Substring]) -> Bool {
    var data = Data(lines.map { $0 + "\n" }.joined().utf8)
    guard data.count <= Self.capacity else { return false }
    data.append(Data(count: Self.capacity - data.count))
    let path = url.path(percentEncoded: false)
    if !FileManager.default.fileExists(atPath: path) {
      FileManager.default.createFile(atPath: path, contents: nil)
    }
    do {
      let file = try FileHandle(forWritingTo: url)
      defer { try? file.close() }
      try file.write(contentsOf: data)
      try file.synchronize()
      return true
    } catch {
      return false
    }
  }
}
