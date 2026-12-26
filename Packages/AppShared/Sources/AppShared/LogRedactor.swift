import Foundation

public enum LogRedactor {
  private static let mark = "…"
  private static let quote = UInt8(ascii: "\"")
  private static let backslash = UInt8(ascii: "\\")
  private static let delimiters = Set(" \t,;(){}[]<>=".utf8)
  private static let queryEnds = Set(" \t,;(){}[]<>\"".utf8)

  public static func redact(_ line: Substring) -> String {
    let bytes = Array(line.utf8)
    var output: [UInt8] = []
    output.reserveCapacity(bytes.count)
    var index = 0
    var tokenStart = 0
    func flush(upTo end: Int) {
      if end > tokenStart {
        output.append(contentsOf: token(bytes[tokenStart..<end]))
      }
    }
    while index < bytes.count {
      let byte = bytes[index]
      if byte == quote {
        flush(upTo: index)
        var end = index + 1
        while end < bytes.count, bytes[end] != quote {
          end += bytes[end] == backslash ? 2 : 1
        }
        let isClosed = end < bytes.count
        output.append(quote)
        output.append(contentsOf: quoted(bytes[(index + 1)..<min(end, bytes.count)]))
        if isClosed { output.append(quote) }
        index = end + 1
        tokenStart = index
      } else if byte == UInt8(ascii: "?"), bytes[tokenStart..<index].contains(UInt8(ascii: "/")) {
        flush(upTo: index)
        while index < bytes.count, !queryEnds.contains(bytes[index]) { index += 1 }
        tokenStart = index
      } else if delimiters.contains(byte) {
        flush(upTo: index)
        output.append(byte)
        index += 1
        tokenStart = index
      } else {
        index += 1
      }
    }
    flush(upTo: bytes.count)
    return String(decoding: output, as: UTF8.self)
  }

  private static func quoted(_ content: ArraySlice<UInt8>) -> [UInt8] {
    let text = String(decoding: content, as: UTF8.self)
    guard !text.isEmpty else { return [] }
    guard !text.contains(where: \.isWhitespace), isIdentifier(text) || isAddress(text) else {
      return Array(mark.utf8)
    }
    let kept = isAddress(text) ? String(text.prefix { $0 != "?" }) : text
    return Array(scrubbed(kept).utf8)
  }

  private static func isIdentifier(_ text: String) -> Bool {
    switch text.first {
    case "@": text.contains(":")
    case "!", "$": text.contains(":") || text.utf8.count >= 40
    default: false
    }
  }

  private static func isAddress(_ text: String) -> Bool {
    ["https://", "http://", "mxc://", "/_"].contains { text.hasPrefix($0) }
  }

  private static func token(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
    Array(scrubbed(String(decoding: bytes, as: UTF8.self)).utf8)
  }

  private static func scrubbed(_ text: String) -> String {
    if ["syt_", "syr_", "mct_", "mcr_", "eyJ"].contains(where: text.contains) { return mark }
    if text.hasPrefix("#"), text.contains(":") { return mark }
    if text.contains("/") {
      return text.split(separator: "/", omittingEmptySubsequences: false)
        .map { segment in
          let isName =
            segment.hasPrefix("%23") || segment.hasPrefix("#") || isEmail(String(segment))
          return isName ? mark : String(segment)
        }
        .joined(separator: "/")
    }
    return isEmail(text) ? mark : text
  }

  private static func isEmail(_ text: String) -> Bool {
    let decoded = text.replacingOccurrences(of: "%40", with: "@")
    guard let at = decoded.firstIndex(of: "@"), at != decoded.startIndex else { return false }
    let domain = decoded[decoded.index(after: at)...]
    return domain.contains(".") && !domain.contains("@")
  }
}
