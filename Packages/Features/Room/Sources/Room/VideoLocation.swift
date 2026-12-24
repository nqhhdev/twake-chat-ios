import Foundation

enum VideoLocation {
  private static let firstBoxes = ["ftyp", "moov", "wide", "mdat", "free", "skip", "pnot"]
  private static let locationType = "\u{A9}xyz"
  private static let xmpId: [UInt8] = [
    0xBE, 0x7A, 0xCF, 0xCB, 0x97, 0xA9, 0x42, 0xE8, 0x9C, 0x71, 0x99, 0x94, 0x91, 0xE3, 0xAF, 0xAC,
  ]

  private struct Box {
    let start: Int
    let body: Int
    let end: Int
    let type: String
    let index: Int
  }

  static func remove(in file: FilePatcher) throws {
    let top = try boxes(in: file, from: 0, to: file.length)
    guard let first = top.first, firstBoxes.contains(first.type),
      top.contains(where: { $0.type == "moov" })
    else { throw MediaEditError.unreadable }
    var droppedTrack = false
    for box in top {
      try visit(box, in: file, droppedTrack: &droppedTrack)
    }
    if droppedTrack, top.contains(where: { $0.type == "moof" }) {
      throw MediaEditError.unreadable
    }
  }

  private static func visit(_ box: Box, in file: FilePatcher, droppedTrack: inout Bool) throws {
    switch box.type {
    case "moov", "udta":
      for child in try children(of: box, in: file) {
        try visit(child, in: file, droppedTrack: &droppedTrack)
      }
    case "trak":
      if try isLocationTrack(box, in: file) {
        try zeroSamples(of: box, in: file)
        try free(box, in: file)
        droppedTrack = true
      } else {
        for child in try children(of: box, in: file) where ["udta", "meta"].contains(child.type) {
          try visit(child, in: file, droppedTrack: &droppedTrack)
        }
      }
    case "meta":
      try removeItems(from: box, in: file)
    case locationType, "loci":
      try free(box, in: file)
    case "XMP_":
      if try hasMarkers(box, in: file) { try free(box, in: file) }
    case "uuid":
      if box.end - box.body >= 16, try file.bytes(at: box.body, count: 16) == xmpId,
        try hasMarkers(box, in: file)
      {
        try free(box, in: file)
      }
    case "cmov":
      throw MediaEditError.unreadable
    default:
      break
    }
  }

  private static func removeItems(from meta: Box, in file: FilePatcher) throws {
    var body = meta.body
    if meta.end - body >= 8, !(try file.bytes(at: body + 4, count: 4).starts(with: "hdlr")) {
      body += 4
    }
    let parts = try boxes(in: file, from: body, to: meta.end)
    var indices: Set<Int> = []
    if let keys = parts.first(where: { $0.type == "keys" }) {
      var position = keys.body + 8
      var index = 1
      while position + 8 <= keys.end {
        let size = try number(in: file, at: position, count: 4)
        guard size >= 8, position + size <= keys.end else { throw MediaEditError.unreadable }
        if LocationMarkers.found(in: try file.bytes(at: position + 8, count: size - 8)) {
          indices.insert(index)
        }
        position += size
        index += 1
      }
    }
    if let list = parts.first(where: { $0.type == "ilst" }) {
      for item in try children(of: list, in: file)
      where indices.contains(item.index) || item.type == locationType {
        try free(item, in: file)
      }
    }
    for part in parts where part.type == "XMP_" || part.type == "xml " {
      if try hasMarkers(part, in: file) { try free(part, in: file) }
    }
  }

  private static func isLocationTrack(_ track: Box, in file: FilePatcher) throws -> Bool {
    guard let media = try child("mdia", of: track, in: file),
      let handler = try child("hdlr", of: media, in: file), handler.end - handler.body >= 12
    else { return false }
    let kind = String(decoding: try file.bytes(at: handler.body + 8, count: 4), as: UTF8.self)
    if kind == "camm" { return true }
    guard let table = try sampleTable(of: track, in: file),
      let description = try child("stsd", of: table, in: file)
    else { return false }
    let data = try file.bytes(at: description.body, count: description.end - description.body)
    let text = String(decoding: data, as: UTF8.self)
    if text.contains("gpmd") || text.contains("camm") { return true }
    return kind == "meta" && LocationMarkers.found(in: data)
  }

  private static func sampleTable(of track: Box, in file: FilePatcher) throws -> Box? {
    guard let media = try child("mdia", of: track, in: file),
      let information = try child("minf", of: media, in: file)
    else { return nil }
    return try child("stbl", of: information, in: file)
  }

  private static func zeroSamples(of track: Box, in file: FilePatcher) throws {
    guard let table = try sampleTable(of: track, in: file),
      let sizes = try child("stsz", of: table, in: file),
      let runs = try child("stsc", of: table, in: file)
    else { throw MediaEditError.unreadable }
    let wide = try child("co64", of: table, in: file)
    guard let offsets = try wide ?? child("stco", of: table, in: file) else {
      throw MediaEditError.unreadable
    }
    let width = wide == nil ? 4 : 8
    let fixedSize = try number(in: file, at: sizes.body + 4, count: 4)
    let sampleCount = try number(in: file, at: sizes.body + 8, count: 4)
    let chunkCount = try number(in: file, at: offsets.body + 4, count: 4)
    let runCount = try number(in: file, at: runs.body + 4, count: 4)
    var sample = 0
    var run = 0
    var perChunk = 0
    for chunk in 1...max(1, chunkCount) where chunk <= chunkCount {
      try Task.checkCancellation()
      while run < runCount,
        try number(in: file, at: runs.body + 8 + run * 12, count: 4) <= chunk
      {
        perChunk = try number(in: file, at: runs.body + 12 + run * 12, count: 4)
        run += 1
      }
      var position = try number(in: file, at: offsets.body + 8 + (chunk - 1) * width, count: width)
      var left = perChunk
      while left > 0, sample < sampleCount {
        let size =
          try fixedSize > 0
          ? fixedSize : number(in: file, at: sizes.body + 12 + sample * 4, count: 4)
        try file.zero(at: position, count: size)
        position += size
        sample += 1
        left -= 1
      }
    }
  }

  private static func free(_ box: Box, in file: FilePatcher) throws {
    try file.write(Array("free".utf8), at: box.start + 4)
    try file.zero(at: box.body, count: box.end - box.body)
  }

  private static func hasMarkers(_ box: Box, in file: FilePatcher) throws -> Bool {
    LocationMarkers.found(in: try file.bytes(at: box.body, count: box.end - box.body))
  }

  private static func number(in file: FilePatcher, at offset: Int, count: Int) throws -> Int {
    try file.bytes(at: offset, count: count).number(at: 0, count: count, littleEndian: false)
  }

  private static func child(_ type: String, of box: Box, in file: FilePatcher) throws -> Box? {
    try children(of: box, in: file).first { $0.type == type }
  }

  private static func children(of box: Box, in file: FilePatcher) throws -> [Box] {
    try boxes(in: file, from: box.body, to: box.end)
  }

  private static func boxes(in file: FilePatcher, from start: Int, to end: Int) throws -> [Box] {
    var found: [Box] = []
    var position = start
    while position + 8 <= end {
      let header = try file.bytes(at: position, count: 8)
      var size = header.number(at: 0, count: 4, littleEndian: false)
      var body = position + 8
      if size == 1 {
        size = try number(in: file, at: position + 8, count: 8)
        body += 8
      } else if size == 0 {
        size = end - position
      }
      guard size >= body - position, size <= end - position else { throw MediaEditError.unreadable }
      found.append(
        Box(
          start: position, body: body, end: position + size,
          type: String(header[4...].map { Character(UnicodeScalar($0)) }),
          index: header.number(at: 4, count: 4, littleEndian: false)))
      position += size
    }
    return found
  }
}
