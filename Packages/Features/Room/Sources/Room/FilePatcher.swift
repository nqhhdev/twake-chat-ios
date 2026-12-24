import Foundation

enum MediaEditError: Error {
  case unreadable
}

final class FilePatcher {
  private static let windowSize = 64 * 1024

  private let handle: FileHandle
  private(set) var length: Int
  private(set) var changed = false
  private var window = Data()
  private var windowStart = 0

  init(url: URL) throws {
    handle = try FileHandle(forUpdating: url)
    length = Int(try handle.seekToEnd())
  }

  deinit {
    try? handle.close()
  }

  func bytes(at offset: Int, count: Int) throws -> [UInt8] {
    guard offset >= 0, count >= 0, offset <= length - count else { throw MediaEditError.unreadable }
    if count > Self.windowSize { return [UInt8](try read(offset, count)) }
    if offset < windowStart || offset + count > windowStart + window.count {
      try Task.checkCancellation()
      windowStart = offset
      window = try read(offset, min(Self.windowSize, length - offset))
    }
    let start = window.startIndex + offset - windowStart
    return [UInt8](window[start..<start + count])
  }

  func byte(at offset: Int) throws -> UInt8 {
    try bytes(at: offset, count: 1)[0]
  }

  func write(_ bytes: [UInt8], at offset: Int) throws {
    guard offset >= 0, offset <= length - bytes.count else { throw MediaEditError.unreadable }
    try handle.seek(toOffset: UInt64(offset))
    try handle.write(contentsOf: bytes)
    window = Data()
    changed = true
  }

  func zero(at offset: Int, count: Int) throws {
    guard offset >= 0, count >= 0, offset <= length - count else { throw MediaEditError.unreadable }
    var done = 0
    while done < count {
      try Task.checkCancellation()
      let step = min(Self.windowSize, count - done)
      try write([UInt8](repeating: 0, count: step), at: offset + done)
      done += step
    }
  }

  func truncate(to size: Int) throws {
    guard size < length else { return }
    try handle.truncate(atOffset: UInt64(size))
    length = size
    window = Data()
    changed = true
  }

  private func read(_ offset: Int, _ count: Int) throws -> Data {
    try handle.seek(toOffset: UInt64(offset))
    var data = Data()
    while data.count < count {
      guard let next = try handle.read(upToCount: count - data.count), !next.isEmpty else {
        throw MediaEditError.unreadable
      }
      data.append(next)
    }
    return data
  }
}

extension [UInt8] {
  func number(at offset: Int, count: Int, littleEndian: Bool) -> Int {
    let slice = self[offset..<offset + count]
    let ordered = littleEndian ? Array(slice.reversed()) : Array(slice)
    return ordered.reduce(0) { $0 << 8 | Int($1) }
  }

  func starts(with text: String, at offset: Int = 0) -> Bool {
    let wanted = Array(text.utf8)
    guard offset >= 0, offset + wanted.count <= count else { return false }
    return self[offset..<offset + wanted.count].elementsEqual(wanted)
  }
}
