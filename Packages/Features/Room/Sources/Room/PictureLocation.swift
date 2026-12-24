import Foundation
import zlib

enum LocationMarkers {
  private static let words = [
    "gps", "location", ":city", ":state", ":country", "countrycode", "provincestate",
  ]

  static func found(in bytes: [UInt8]) -> Bool {
    let text = String(decoding: bytes.filter { $0 != 0 }, as: UTF8.self).lowercased()
    return words.contains { text.contains($0) }
  }
}

enum IptcMarkers {
  private static let datasets: Set<UInt8> = [26, 27, 90, 92, 95, 100, 101]

  static func found(in bytes: [UInt8]) -> Bool {
    bytes.indices.dropLast(2).contains {
      bytes[$0] == 0x1C && bytes[$0 + 1] == 2 && datasets.contains(bytes[$0 + 2])
    }
  }
}

struct TiffEditor {
  private static let typeSizes = [0, 1, 1, 2, 4, 8, 1, 1, 2, 4, 8, 4, 8, 4]
  private static let exifPointer = 0x8769
  private static let gpsPointer = 0x8825
  private static let subPointers = 330
  private static let xmpTag = 700
  private static let iptcTags = [33723, 34377]

  private let file: FilePatcher
  private let base: Int
  private let length: Int
  private var littleEndian = true
  private var visited: Set<Int> = []

  private struct Entry {
    let raw: [UInt8]
    let tag: Int
    let type: Int
    let values: Int
    let pointer: Int
  }

  static func removeLocation(in file: FilePatcher, base: Int, length: Int) throws {
    var editor = TiffEditor(file: file, base: base, length: length)
    try editor.run()
  }

  private init(file: FilePatcher, base: Int, length: Int) {
    self.file = file
    self.base = base
    self.length = length
  }

  private mutating func run() throws {
    let header = try read(0, 8)
    if header.starts(with: "II") {
      littleEndian = true
    } else if header.starts(with: "MM") {
      littleEndian = false
    } else {
      throw MediaEditError.unreadable
    }
    guard number(header, 2, 2) == 42 else { throw MediaEditError.unreadable }
    var next = number(header, 4, 4)
    while next != 0 {
      next = try directory(at: next)
    }
  }

  private mutating func directory(at offset: Int) throws -> Int {
    guard visited.insert(offset).inserted else { return 0 }
    guard visited.count <= 1000 else { throw MediaEditError.unreadable }
    let entries = try entries(at: offset)
    let next = number(try read(offset + 2 + entries.count * 12, 4), 0, 4)
    var kept: [Entry] = []
    for entry in entries {
      switch entry.tag {
      case Self.gpsPointer:
        try wipeDirectory(at: entry.pointer)
        continue
      case Self.xmpTag where LocationMarkers.found(in: try value(of: entry)):
        try wipeValue(of: entry)
        continue
      case let tag where try Self.iptcTags.contains(tag) && IptcMarkers.found(in: value(of: entry)):
        try wipeValue(of: entry)
        continue
      case Self.exifPointer:
        _ = try directory(at: entry.pointer)
      case Self.subPointers:
        for child in try pointers(of: entry) { _ = try directory(at: child) }
      default:
        break
      }
      kept.append(entry)
    }
    if kept.count < entries.count {
      var table = bytes(kept.count, 2) + kept.flatMap(\.raw) + bytes(next, 4)
      table += [UInt8](repeating: 0, count: (entries.count - kept.count) * 12)
      try write(table, offset)
    }
    return next
  }

  private func entries(at offset: Int) throws -> [Entry] {
    let count = number(try read(offset, 2), 0, 2)
    guard count <= 4096 else { throw MediaEditError.unreadable }
    let table = try read(offset + 2, count * 12)
    return (0..<count).map { index in
      let raw = Array(table[index * 12..<(index + 1) * 12])
      return Entry(
        raw: raw, tag: number(raw, 0, 2), type: number(raw, 2, 2), values: number(raw, 4, 4),
        pointer: number(raw, 8, 4))
    }
  }

  private func size(of entry: Entry) -> Int {
    entry.type < Self.typeSizes.count ? Self.typeSizes[entry.type] * entry.values : 0
  }

  private func value(of entry: Entry) throws -> [UInt8] {
    let size = size(of: entry)
    return size <= 4 ? Array(entry.raw[8..<8 + max(0, size)]) : try read(entry.pointer, size)
  }

  private func pointers(of entry: Entry) throws -> [Int] {
    let data = try value(of: entry)
    return stride(from: 0, to: data.count - 3, by: 4).map { number(data, $0, 4) }
  }

  private func wipeValue(of entry: Entry) throws {
    let size = size(of: entry)
    guard size > 4 else { return }
    guard entry.pointer >= 0, entry.pointer <= length - size else {
      throw MediaEditError.unreadable
    }
    try file.zero(at: base + entry.pointer, count: size)
  }

  private func wipeDirectory(at offset: Int) throws {
    let entries = try entries(at: offset)
    for entry in entries { try wipeValue(of: entry) }
    try write([UInt8](repeating: 0, count: 2 + entries.count * 12), offset)
  }

  private func read(_ offset: Int, _ count: Int) throws -> [UInt8] {
    guard offset >= 0, count >= 0, offset <= length - count else { throw MediaEditError.unreadable }
    return try file.bytes(at: base + offset, count: count)
  }

  private func write(_ data: [UInt8], _ offset: Int) throws {
    guard offset >= 0, offset <= length - data.count else { throw MediaEditError.unreadable }
    try file.write(data, at: base + offset)
  }

  private func number(_ data: [UInt8], _ offset: Int, _ count: Int) -> Int {
    data.number(at: offset, count: count, littleEndian: littleEndian)
  }

  private func bytes(_ value: Int, _ count: Int) -> [UInt8] {
    let big = (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * (count - 1 - $0))) }
    return littleEndian ? big.reversed() : big
  }
}

enum JpegLocation {
  private static let exifHeader = "Exif\0\0"
  private static let xmpHeader = "http://ns.adobe.com/xap/1.0/\0"
  private static let extendedHeader = "http://ns.adobe.com/xmp/extension/\0"

  static func remove(in file: FilePatcher) throws {
    var position = 0
    var extended: [(Int, Int)] = []
    var foundXmp = false
    while position < file.length {
      position = try image(in: file, at: position, extended: &extended, foundXmp: &foundXmp)
      var next = position
      while next < file.length, try file.byte(at: next) == 0 { next += 1 }
      guard next + 3 <= file.length, try file.bytes(at: next, count: 3) == [0xFF, 0xD8, 0xFF]
      else { break }
      position = next
    }
    try file.truncate(to: position)
    if foundXmp {
      for segment in extended { try file.zero(at: segment.0, count: segment.1) }
    }
  }

  private static func image(
    in file: FilePatcher, at start: Int, extended: inout [(Int, Int)], foundXmp: inout Bool
  ) throws -> Int {
    guard try file.bytes(at: start, count: 2) == [0xFF, 0xD8] else {
      throw MediaEditError.unreadable
    }
    var position = start + 2
    while true {
      guard try file.byte(at: position) == 0xFF else { throw MediaEditError.unreadable }
      let marker = try file.byte(at: position + 1)
      if marker == 0xFF {
        position += 1
        continue
      }
      position += 2
      if marker == 0xD9 { return position }
      if marker == 0x01 || (0xD0...0xD8).contains(marker) { continue }
      let size = try file.bytes(at: position, count: 2).number(
        at: 0, count: 2, littleEndian: false)
      guard size >= 2 else { throw MediaEditError.unreadable }
      let payload = position + 2
      let count = size - 2
      if marker == 0xE1 {
        let data = try file.bytes(at: payload, count: count)
        if data.starts(with: exifHeader) {
          try TiffEditor.removeLocation(in: file, base: payload + 6, length: count - 6)
        } else if data.starts(with: extendedHeader) {
          extended.append((payload, count))
          if LocationMarkers.found(in: data) { foundXmp = true }
        } else if data.starts(with: xmpHeader), LocationMarkers.found(in: data) {
          foundXmp = true
          try file.zero(at: payload, count: count)
        }
      } else if marker == 0xED, IptcMarkers.found(in: try file.bytes(at: payload, count: count)) {
        try file.zero(at: payload, count: count)
      }
      position = payload + count
      if marker == 0xDA { position = try endOfScan(in: file, from: position) }
    }
  }

  private static func endOfScan(in file: FilePatcher, from start: Int) throws -> Int {
    var position = start
    while position + 1 < file.length {
      let chunk = try file.bytes(at: position, count: min(32 * 1024, file.length - position))
      for index in 0..<chunk.count - 1 where chunk[index] == 0xFF {
        let next = chunk[index + 1]
        if next != 0, next != 0xFF, !(0xD0...0xD7).contains(next) { return position + index }
      }
      position += chunk.count - 1
    }
    throw MediaEditError.unreadable
  }
}

enum PngLocation {
  static func remove(in file: FilePatcher) throws {
    var position = 8
    while true {
      let header = try file.bytes(at: position, count: 8)
      let count = header.number(at: 0, count: 4, littleEndian: false)
      let type = String(decoding: header[4...], as: UTF8.self)
      let data = position + 8
      let end = data + count + 4
      guard end <= file.length else { throw MediaEditError.unreadable }
      if type == "eXIf", count >= 8 {
        let prefix = try file.bytes(at: data, count: 6).starts(with: "Exif\0\0") ? 6 : 0
        try TiffEditor.removeLocation(in: file, base: data + prefix, length: count - prefix)
        try seal(file, position: position, count: count)
      } else if ["iTXt", "tEXt", "zTXt"].contains(type) {
        if isLocationText(try file.bytes(at: data, count: count), type: type) {
          try file.write(Array("paDd".utf8), at: position + 4)
          try file.zero(at: data, count: count)
          try seal(file, position: position, count: count)
        }
      }
      position = end
      if type == "IEND" { break }
    }
    try file.truncate(to: position)
  }

  private static func isLocationText(_ data: [UInt8], type: String) -> Bool {
    let keyword = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
    if keyword.hasPrefix("Raw profile type ") { return true }
    let compressed =
      type == "zTXt" || (type == "iTXt" && data.dropFirst(keyword.utf8.count + 1).first == 1)
    if keyword == "XML:com.adobe.xmp", compressed { return true }
    return LocationMarkers.found(in: data)
  }

  private static func seal(_ file: FilePatcher, position: Int, count: Int) throws {
    var checksum = crc32(0, nil, 0)
    var done = 0
    while done < count + 4 {
      let step = min(32 * 1024, count + 4 - done)
      let chunk = try file.bytes(at: position + 4 + done, count: step)
      checksum = chunk.withUnsafeBufferPointer { crc32(checksum, $0.baseAddress, uInt($0.count)) }
      done += step
    }
    let value = UInt32(truncatingIfNeeded: checksum).bigEndian
    let bytes = withUnsafeBytes(of: value) { [UInt8]($0) }
    if try file.bytes(at: position + 8 + count, count: 4) != bytes {
      try file.write(bytes, at: position + 8 + count)
    }
  }
}

enum WebPLocation {
  static func remove(in file: FilePatcher) throws {
    let size = try file.bytes(at: 4, count: 4).number(at: 0, count: 4, littleEndian: true)
    let total = size + 8
    guard total <= file.length else { throw MediaEditError.unreadable }
    var position = 12
    var flags: Int?
    var removedXmp = false
    while position + 8 <= total {
      let header = try file.bytes(at: position, count: 8)
      let count = header.number(at: 4, count: 4, littleEndian: true)
      let data = position + 8
      guard data + count <= total else { throw MediaEditError.unreadable }
      if header.starts(with: "VP8X"), count >= 1 {
        flags = data
      } else if header.starts(with: "EXIF"), count >= 8 {
        let prefix = try file.bytes(at: data, count: 6).starts(with: "Exif\0\0") ? 6 : 0
        try TiffEditor.removeLocation(in: file, base: data + prefix, length: count - prefix)
      } else if header.starts(with: "XMP "),
        LocationMarkers.found(in: try file.bytes(at: data, count: count))
      {
        try file.write(Array("JUNK".utf8), at: position)
        try file.zero(at: data, count: count)
        removedXmp = true
      }
      position = data + count + count % 2
    }
    if removedXmp, let flags {
      try file.write([try file.byte(at: flags) & ~0x04], at: flags)
    }
    try file.truncate(to: total + size % 2)
  }
}

enum GifLocation {
  static func remove(in file: FilePatcher) throws {
    let screen = try file.bytes(at: 6, count: 7)
    var position = 13 + colorTable(screen[4])
    while true {
      try Task.checkCancellation()
      let block = try file.byte(at: position)
      if block == 0x3B { break }
      if block == 0x2C {
        let flags = try file.byte(at: position + 9)
        position = try endOfSubBlocks(in: file, from: position + 11 + colorTable(flags))
      } else if block == 0x21 {
        let label = try file.byte(at: position + 1)
        let end = try endOfSubBlocks(in: file, from: position + 2)
        if label == 0xFF, end - position > 14,
          try file.bytes(at: position + 3, count: 11).starts(with: "XMP DataXMP"),
          LocationMarkers.found(in: try file.bytes(at: position, count: end - position))
        {
          try blank(in: file, at: position, count: end - position)
        }
        position = end
      } else {
        throw MediaEditError.unreadable
      }
    }
    try file.truncate(to: position + 1)
  }

  private static func colorTable(_ flags: UInt8) -> Int {
    flags & 0x80 == 0 ? 0 : 3 << (Int(flags & 0x07) + 1)
  }

  private static func endOfSubBlocks(in file: FilePatcher, from start: Int) throws -> Int {
    var position = start
    while true {
      let size = Int(try file.byte(at: position))
      position += size + 1
      if size == 0 { return position }
    }
  }

  private static func blank(in file: FilePatcher, at start: Int, count: Int) throws {
    var comment: [UInt8] = [0x21, 0xFE]
    var left = count - 3
    while left > 0 {
      var step = min(256, left)
      if left - step == 1 { step -= 1 }
      comment.append(UInt8(step - 1))
      comment += [UInt8](repeating: 0x20, count: step - 1)
      left -= step
    }
    comment.append(0)
    try file.write(comment, at: start)
  }
}
