import Foundation
import UniformTypeIdentifiers
import zlib

enum CleaningError: Error {
  case unreadable
  case unsupported
}

enum PictureCleaner {
  static let types: [UTType] = [.jpeg, .png, .gif, .webP, .tiff]

  static func clean(_ data: Data, type: UTType, orientation: Int, into file: FileHandle) throws {
    let source = ByteSource(data: data)
    switch type {
    case .jpeg: try jpeg(source, orientation, file)
    case .png: try png(source, orientation, file)
    case .gif: try gif(source, file)
    case .webP: try webP(source, orientation, file)
    case .tiff: try TiffRewriter.rewrite(source, into: file)
    default: throw CleaningError.unsupported
    }
  }

  private static func orientationBlock(_ orientation: Int) -> [UInt8] {
    [0x4D, 0x4D, 0, 42, 0, 0, 0, 8, 0, 1, 0x01, 0x12, 0, 3, 0, 0, 0, 1]
      + [0, UInt8(clamping: orientation), 0, 0, 0, 0, 0, 0]
  }

  private static func jpeg(_ source: ByteSource, _ orientation: Int, _ file: FileHandle) throws {
    guard try source.bytes(0, 2) == [0xFF, 0xD8] else { throw CleaningError.unreadable }
    try file.write(contentsOf: [0xFF, 0xD8])
    var position = 2
    var isOriented = orientation == 1
    while true {
      try Task.checkCancellation()
      guard try source.byte(position) == 0xFF else { throw CleaningError.unreadable }
      let marker = try source.byte(position + 1)
      if marker == 0xFF {
        position += 1
        continue
      }
      position += 2
      if marker == 0xD9 {
        try file.write(contentsOf: [0xFF, 0xD9])
        return
      }
      if marker == 0x01 || (0xD0...0xD8).contains(marker) { continue }
      let count = try source.number(position, 2) - 2
      let payload = position + 2
      guard count >= 0 else { throw CleaningError.unreadable }
      let end = payload + count
      let isImageData = (0xC0...0xCF).contains(marker) || (0xDA...0xDD).contains(marker)
      if isImageData, !isOriented {
        let exif = Array("Exif\0\0".utf8) + orientationBlock(orientation)
        try file.write(contentsOf: segment(0xE1, exif))
        isOriented = true
      }
      if isImageData {
        try file.write(contentsOf: [0xFF, marker])
        try source.copy(position..<end, into: file)
      } else if marker == 0xE0, count >= 14, try source.matches("JFIF\0", at: payload) {
        try file.write(contentsOf: segment(0xE0, try source.bytes(payload, 12) + [0, 0]))
      } else if marker == 0xE2, try source.matches("ICC_PROFILE\0", at: payload) {
        try file.write(contentsOf: segment(0xE2, try source.bytes(payload, count)))
      } else if marker == 0xEE, count >= 12, try source.matches("Adobe", at: payload) {
        try file.write(contentsOf: segment(0xEE, try source.bytes(payload, 12)))
      }
      position = end
      if marker == 0xDA {
        position = try source.endOfScan(from: end)
        try source.copy(end..<position, into: file)
      }
    }
  }

  private static func segment(_ marker: UInt8, _ payload: [UInt8]) -> [UInt8] {
    let size = payload.count + 2
    return [0xFF, marker, UInt8(size >> 8), UInt8(size & 0xFF)] + payload
  }

  private static let pngChunks: Set = [
    "IHDR", "PLTE", "IDAT", "IEND", "tRNS", "cHRM", "gAMA", "iCCP", "sBIT", "sRGB", "cICP",
    "mDCv", "cLLi", "acTL", "fcTL", "fdAT",
  ]

  private static func png(_ source: ByteSource, _ orientation: Int, _ file: FileHandle) throws {
    try source.copy(0..<8, into: file)
    var position = 8
    var type = ""
    while type != "IEND" {
      try Task.checkCancellation()
      let count = try source.number(position, 4)
      type = try source.text(position + 4, 4)
      let end = position + 12 + count
      if pngChunks.contains(type) { try source.copy(position..<end, into: file) }
      if type == "IHDR", orientation != 1 {
        let body = Array("eXIf".utf8) + orientationBlock(orientation)
        let checksum = body.withUnsafeBufferPointer {
          crc32(0, $0.baseAddress, uInt($0.count))
        }
        try file.write(
          contentsOf: bytes(body.count - 4, 4) + body + bytes(Int(checksum), 4))
      }
      position = end
    }
  }

  private static func gif(_ source: ByteSource, _ file: FileHandle) throws {
    var position = 13 + colorTable(try source.byte(10))
    try source.copy(0..<position, into: file)
    while true {
      try Task.checkCancellation()
      let block = try source.byte(position)
      if block == 0x3B {
        try file.write(contentsOf: [0x3B])
        return
      }
      if block == 0x2C {
        let data = position + 11 + colorTable(try source.byte(position + 9))
        let end = try endOfSubBlocks(source, from: data)
        try source.copy(position..<end, into: file)
        position = end
      } else if block == 0x21 {
        let label = try source.byte(position + 1)
        let end = try endOfSubBlocks(source, from: position + 2)
        if label == 0xF9, end - position == 8 {
          try source.copy(position..<end, into: file)
        } else if label == 0xFF, try source.matches("ICCRGBG1012", at: position + 3) {
          try source.copy(position..<end, into: file)
        } else if label == 0xFF,
          try source.matches("NETSCAPE2.0", at: position + 3)
            || source.matches("ANIMEXTS1.0", at: position + 3),
          try source.bytes(position + 14, 2) == [3, 1]
        {
          try source.copy(position..<position + 18, into: file)
          try file.write(contentsOf: [0])
        }
        position = end
      } else {
        throw CleaningError.unreadable
      }
    }
  }

  private static func colorTable(_ flags: UInt8) -> Int {
    flags & 0x80 == 0 ? 0 : 3 << (Int(flags & 0x07) + 1)
  }

  private static func endOfSubBlocks(_ source: ByteSource, from start: Int) throws -> Int {
    var position = start
    while true {
      let size = Int(try source.byte(position))
      position += size + 1
      if size == 0 { return position }
    }
  }

  private static func webP(_ source: ByteSource, _ orientation: Int, _ file: FileHandle) throws {
    let total = try source.number(4, 4, littleEndian: true) + 8
    var chunks = try webPChunks(
      source, 12..<total, keeping: ["VP8 ", "VP8L", "VP8X", "ALPH", "ANIM", "ANMF", "ICCP"])
    let isExtended = chunks.count > 8 && Array(chunks.prefix(4)) == Array("VP8X".utf8)
    if isExtended {
      chunks[8] &= ~0x0C
      if orientation != 1 {
        chunks[8] |= 0x08
        chunks += webPChunk("EXIF", orientationBlock(orientation))
      }
    }
    try file.write(
      contentsOf: Array("RIFF".utf8) + bytes(chunks.count + 4, 4).reversed()
        + Array("WEBP".utf8))
    try file.write(contentsOf: chunks)
  }

  private static func webPChunks(_ source: ByteSource, _ range: Range<Int>, keeping: Set<String>)
    throws -> [UInt8]
  {
    var position = range.lowerBound
    var kept: [UInt8] = []
    while position + 8 <= range.upperBound {
      try Task.checkCancellation()
      let type = try source.text(position, 4)
      let count = try source.number(position + 4, 4, littleEndian: true)
      let body = position + 8
      guard body + count <= range.upperBound else { throw CleaningError.unreadable }
      if keeping.contains(type) {
        if type == "ANMF", count >= 16 {
          let frames = try webPChunks(
            source, body + 16..<body + count, keeping: ["VP8 ", "VP8L", "ALPH"])
          kept += webPChunk(type, try source.bytes(body, 16) + frames)
        } else {
          kept += webPChunk(type, try source.bytes(body, count))
        }
      }
      position = body + count + count % 2
    }
    return kept
  }

  private static func webPChunk(_ type: String, _ body: [UInt8]) -> [UInt8] {
    Array(type.utf8) + bytes(body.count, 4).reversed() + body
      + [UInt8](repeating: 0, count: body.count % 2)
  }

  static func bytes(_ value: Int, _ count: Int) -> [UInt8] {
    (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * (count - 1 - $0))) }
  }
}

struct ByteSource {
  let data: Data

  func range(_ range: Range<Int>) throws -> Data {
    guard range.lowerBound >= 0, range.upperBound <= data.count else {
      throw CleaningError.unreadable
    }
    return data[data.startIndex + range.lowerBound..<data.startIndex + range.upperBound]
  }

  func bytes(_ offset: Int, _ count: Int) throws -> [UInt8] {
    guard count >= 0 else { throw CleaningError.unreadable }
    return [UInt8](try range(offset..<offset + count))
  }

  func byte(_ offset: Int) throws -> UInt8 {
    guard offset >= 0, offset < data.count else { throw CleaningError.unreadable }
    return data[data.startIndex + offset]
  }

  func number(_ offset: Int, _ count: Int, littleEndian: Bool = false) throws -> Int {
    let read = try bytes(offset, count)
    return (littleEndian ? read.reversed() : read).reduce(0) { $0 << 8 | Int($1) }
  }

  func text(_ offset: Int, _ count: Int) throws -> String {
    String(decoding: try bytes(offset, count), as: UTF8.self)
  }

  func matches(_ text: String, at offset: Int) throws -> Bool {
    let wanted = Array(text.utf8)
    guard offset + wanted.count <= data.count else { return false }
    return try bytes(offset, wanted.count) == wanted
  }

  func copy(_ range: Range<Int>, into file: FileHandle) throws {
    try file.write(contentsOf: try self.range(range))
  }

  func endOfScan(from start: Int) throws -> Int {
    var position = start
    while true {
      let next = try byte(position + 1)
      if try byte(position) == 0xFF, next != 0, next != 0xFF, !(0xD0...0xD7).contains(next) {
        return position
      }
      position += 1
    }
  }
}
