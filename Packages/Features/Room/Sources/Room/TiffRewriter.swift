import Foundation

struct TiffRewriter {
  private static let typeSizes = [0, 1, 1, 2, 4, 8, 1, 1, 2, 4, 8, 4, 8]
  private static let keptTags: Set = [
    254, 256, 257, 258, 259, 262, 266, 273, 274, 277, 278, 279, 282, 283, 284, 296, 317, 320, 322,
    323, 324, 325, 338, 339, 347, 529, 530, 531, 532, 34675,
  ]
  private static let dataTags = [273: 279, 324: 325]

  private struct Entry {
    var tag: Int
    var type: Int
    var values: Int
    var value: [UInt8]
  }

  private let source: ByteSource
  private let file: FileHandle
  private let littleEndian: Bool

  static func rewrite(_ source: ByteSource, into file: FileHandle) throws {
    let order = try source.text(0, 2)
    guard order == "II" || order == "MM" else { throw CleaningError.unreadable }
    let rewriter = TiffRewriter(source: source, file: file, littleEndian: order == "II")
    guard try rewriter.number(2, 2) == 42 else { throw CleaningError.unsupported }
    try rewriter.pages()
  }

  private func pages() throws {
    try source.copy(0..<4, into: file)
    try file.write(contentsOf: encode(0, 4))
    var link: UInt64 = 4
    var next = try number(4, 4)
    var visited: Set<Int> = []
    while next != 0, visited.insert(next).inserted, visited.count <= 1000 {
      try Task.checkCancellation()
      let count = try number(next, 2)
      var entries = try (0..<count).compactMap { try entry(at: next + 2 + $0 * 12) }
      next = try number(next + 2 + count * 12, 4)
      if let kind = entries.first(where: { $0.tag == 254 }),
        (try values(of: kind).first ?? 0) & 1 == 1
      {
        continue
      }
      if let compression = entries.first(where: { $0.tag == 259 }),
        try values(of: compression).first == 6
      {
        throw CleaningError.unsupported
      }
      try copyImageData(&entries)
      for index in entries.indices where entries[index].value.count > 4 {
        let offset = try end()
        try file.write(contentsOf: entries[index].value)
        entries[index].value = encode(offset, 4)
      }
      let directory = try end()
      var table = encode(entries.count, 2)
      for entry in entries {
        table += encode(entry.tag, 2) + encode(entry.type, 2) + encode(entry.values, 4)
        table += entry.value + [UInt8](repeating: 0, count: 4 - entry.value.count)
      }
      try file.write(contentsOf: table + encode(0, 4))
      try file.seek(toOffset: link)
      try file.write(contentsOf: encode(directory, 4))
      link = UInt64(directory + table.count)
      try file.seekToEnd()
    }
    if link == 4 { throw CleaningError.unreadable }
  }

  private func entry(at offset: Int) throws -> Entry? {
    let tag = try number(offset, 2)
    let type = try number(offset + 2, 2)
    guard Self.keptTags.contains(tag), type < Self.typeSizes.count else { return nil }
    let values = try number(offset + 4, 4)
    let size = Self.typeSizes[type] * values
    let start = size <= 4 ? offset + 8 : try number(offset + 8, 4)
    return Entry(tag: tag, type: type, values: values, value: try source.bytes(start, size))
  }

  private func copyImageData(_ entries: inout [Entry]) throws {
    for (offsetsTag, countsTag) in Self.dataTags {
      guard let index = entries.firstIndex(where: { $0.tag == offsetsTag }),
        let counts = entries.first(where: { $0.tag == countsTag })
      else { continue }
      var offsets: [UInt8] = []
      for (start, size) in zip(try values(of: entries[index]), try values(of: counts)) {
        offsets += encode(try end(), 4)
        try source.copy(start..<start + size, into: file)
      }
      entries[index] = Entry(
        tag: offsetsTag, type: 4, values: offsets.count / 4, value: offsets)
    }
  }

  private func values(of entry: Entry) throws -> [Int] {
    let width = Self.typeSizes[entry.type]
    let read = ByteSource(data: Data(entry.value))
    return try (0..<entry.values).map {
      try read.number($0 * width, width, littleEndian: littleEndian)
    }
  }

  private func end() throws -> Int {
    var position = Int(try file.seekToEnd())
    if position % 2 == 1 {
      try file.write(contentsOf: [0])
      position += 1
    }
    return position
  }

  private func number(_ offset: Int, _ count: Int) throws -> Int {
    try source.number(offset, count, littleEndian: littleEndian)
  }

  private func encode(_ value: Int, _ count: Int) -> [UInt8] {
    let big = PictureCleaner.bytes(value, count)
    return littleEndian ? big.reversed() : big
  }
}
