import Foundation

public enum LogRedactor {
  public static func redact(_ line: Substring) -> String? {
    guard let header = Header(line) else { return nil }
    var rest = line[header.end...]
    var spans: Substring?
    if let range = rest.range(of: " | spans: ", options: .backwards) {
      spans = rest[range.upperBound...]
      rest = rest[..<range.lowerBound]
    }
    var location: Substring?
    if let range = rest.range(of: " | ", options: .backwards),
      isLocation(rest[range.upperBound...])
    {
      location = rest[range.upperBound...]
      rest = rest[..<range.lowerBound]
    }
    var message = Filter(text: rest, isSpans: false)
    var result = String(line[..<header.end]) + message.run()
    if let location { result += " | " + location }
    if let spans, !message.isCut {
      var filter = Filter(text: spans, isSpans: true)
      result += " | spans: " + filter.run()
    }
    return result
  }

  private static func isLocation(_ text: Substring) -> Bool {
    if text == "DebugLog.swift" { return true }
    guard ["crates/", "bindings/", "<crates.io>/"].contains(where: text.hasPrefix),
      let colon = text.lastIndex(of: ":"), text[..<colon].hasSuffix(".rs")
    else { return false }
    let number = text[text.index(after: colon)...]
    return !number.isEmpty && number.allSatisfy(\.isNumber) && !text.contains(" ")
  }

  private struct Header {
    let end: Substring.Index

    init?(_ line: Substring) {
      let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
      guard parts.count >= 3, Self.isTime(parts[0]),
        ["TRACE", "DEBUG", "INFO", "WARN", "ERROR"].contains(parts[1]),
        parts[2].hasSuffix(":"),
        parts[2].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_:".contains($0)) })
      else { return nil }
      end = parts[2].endIndex
    }

    private static func isTime(_ text: Substring) -> Bool {
      let shape = "0000-00-00T00:00:00"
      guard text.count > shape.count, text.hasSuffix("Z") else { return false }
      let fits = zip(text, shape).allSatisfy { character, expected in
        expected == "0" ? character.isNumber : character == expected
      }
      let fraction = text.dropFirst(shape.count).dropLast()
      return fits && fraction.allSatisfy { ".0123456789".contains($0) }
    }
  }

  private struct Filter {
    private static let mark = "…"
    private static let delimiters: Set<Character> = [
      " ", "\t", ",", ";", "(", ")", "[", "]", "{", "}", "<", ">", "|", "\"",
    ]
    private static let openers: Set<Character> = ["(", "[", "{"]
    private static let closers: Set<Character> = [")", "]", "}"]
    private static let beforeQuote: Set<Character> = [" ", "(", "[", "{", "=", ":", ",", "."]
    private static let afterQuote: Set<Character> = [
      " ", ")", "]", "}", ",", ":", ".", ";", "|", ">",
    ]
    private static let methods: Set<Substring> = [
      "GET", "PUT", "POST", "DELETE", "HEAD", "PATCH", "OPTIONS", "OK",
    ]
    private static let freeText = [
      "name", "topic", "body", "content", "text", "reason", "message", "msg", "err", "title",
      "caption", "query", "term", "alias", "description", "subject", "display", "bearer",
      "password", "passphrase", "secret", "key", "token", "recovery", "identifier", "address",
      "email", "file", "path",
    ]
    private static let units = [
      "ns", "µs", "us", "ms", "s", "m", "h", "B", "kB", "KB", "MB", "GB", "KiB", "MiB",
    ]

    private let text: [Character]
    private let isSpans: Bool
    private var output = ""
    private var index = 0
    private var key: String?
    private var isTainted = false
    private var depth = 0
    private var spanDepth = 0
    private(set) var isCut = false

    init(text: Substring, isSpans: Bool) {
      self.text = Array(Self.maskingGroups(String(text)))
      self.isSpans = isSpans
    }

    mutating func run() -> String {
      while index < text.count, !isCut {
        let character = text[index]
        if character == "\"" || (character == "'" && !isApostrophe(at: index)) {
          quoted(character)
        } else if Self.delimiters.contains(character) {
          delimiter(character)
        } else {
          word()
        }
      }
      return output
    }

    private func isApostrophe(at position: Int) -> Bool {
      position > 0 && position + 1 < text.count && text[position - 1].isLetter
        && text[position + 1].isLetter
    }

    private mutating func delimiter(_ character: Character) {
      output.append(character)
      index += 1
      if Self.openers.contains(character) {
        if isTainted { depth += 1 }
        if isSpans {
          spanDepth += 1
          if spanDepth == 1 { reset() }
        }
      } else if Self.closers.contains(character) {
        if isTainted, depth > 0 { depth -= 1 } else { reset() }
        if isSpans, spanDepth > 0 {
          spanDepth -= 1
          if spanDepth == 0 { reset() }
        }
      }
    }

    private mutating func reset() {
      key = nil
      isTainted = false
      depth = 0
    }

    private mutating func quoted(_ quote: Character) {
      var end = index + 1
      while end < text.count, text[end] != quote {
        end += text[end] == "\\" ? 2 : 1
      }
      let opens = index == 0 || Self.beforeQuote.contains(text[index - 1])
      let closes =
        end < text.count && (end + 1 == text.count || Self.afterQuote.contains(text[end + 1]))
      guard opens, closes else {
        output += Self.mark
        isCut = true
        return
      }
      let content = Substring(String(text[(index + 1)..<end]))
      let kept: String
      if content.isEmpty {
        kept = ""
      } else if Self.isIdentifier(content) {
        kept = String(content)
      } else if let url = Self.matrixURL(content) {
        kept = url
      } else if key == "device_id", Self.isDevice(content) {
        kept = String(content)
      } else {
        kept = Self.mark
      }
      output += "\(quote)\(kept)\(quote)"
      key = nil
      index = end + 1
    }

    private mutating func word() {
      let start = index
      while index < text.count {
        let character = text[index]
        if Self.delimiters.contains(character) { break }
        if character == "'", !isApostrophe(at: index) { break }
        index += 1
      }
      classify(Substring(String(text[start..<index])))
    }

    private var isBeforeBracket: Bool {
      var next = index
      while next < text.count, text[next] == " " { next += 1 }
      return next < text.count && Self.openers.contains(text[next])
    }

    private mutating func classify(_ token: Substring) {
      var core = token
      var tail = ""
      while let last = core.last, ".!?:".contains(last), core.count > 1 {
        if last == ":", Self.isName(core.dropLast()) { break }
        tail.insert(last, at: tail.startIndex)
        core = core.dropLast()
      }
      if Self.isIdentifier(core) {
        output += core + tail
        key = nil
      } else if let url = Self.matrixURL(core) {
        output += url + tail
        key = nil
      } else if let split = Self.split(token) {
        assignment(split.name, split.separator, split.value)
      } else {
        value(core, tail: tail)
      }
    }

    private mutating func assignment(_ name: Substring, _ separator: Character, _ rest: Substring) {
      if isTainted, !name.allSatisfy({ $0.isLowercase || $0.isNumber || $0 == "_" }) {
        output += Self.mark
        return
      }
      reset()
      output += name
      output.append(separator)
      key = name.lowercased()
      isTainted = Self.freeText.contains { name.lowercased().contains($0) }
      if !rest.isEmpty { classify(rest) }
    }

    private mutating func value(_ core: Substring, tail: String) {
      if core.allSatisfy({ "-=+*.:!?#&".contains($0) }) {
        output += core + tail
        return
      }
      if isTainted {
        output += Self.mark
        return
      }
      let isHarmless =
        Self.isNumber(core) || core == "true" || core == "false" || core == "None"
        || Self.methods.contains(core)
      if isSpans, spanDepth == 0, Self.isName(core),
        isBeforeBracket || core.allSatisfy({ $0.isLowercase || $0.isNumber || $0 == "_" })
      {
        output += core + tail
      } else if core == "Bearer" {
        output += core + tail
        key = "bearer"
        isTainted = true
      } else if isHarmless {
        output += core + tail
        key = nil
      } else if key == nil {
        if Self.isWord(core) || Self.isModule(core) || Self.isErrorType(core) {
          output += core + tail
        } else {
          output += Self.mark
          isTainted = core.contains("/")
        }
      } else if key == "device_id", Self.isDevice(core) {
        output += core + tail
        key = nil
      } else if Self.isErrorType(core) {
        output += core + tail
        key = nil
      } else if isBeforeBracket, Self.isWord(core) {
        output += core + tail
      } else {
        output += Self.mark
        isTainted = true
        key = nil
      }
    }

    private static func split(
      _ token: Substring
    ) -> (name: Substring, separator: Character, value: Substring)? {
      guard let at = token.firstIndex(where: { $0 == "=" || $0 == ":" }) else { return nil }
      let name = token[..<at]
      let value = token[token.index(after: at)...]
      guard isName(name), !(token[at] == ":" && value.hasPrefix(":")) else { return nil }
      return (name, token[at], value)
    }

    private static func isName(_ text: Substring) -> Bool {
      guard let first = text.first, first.isASCII, first.isLetter || first == "_" else {
        return false
      }
      return text.count <= 40
        && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
    }

    private static func isWord(_ text: Substring) -> Bool {
      guard text.count < 16, let first = text.first else { return false }
      let parts = text.split(separator: "'", omittingEmptySubsequences: false)
      guard parts.count <= 2,
        parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isLetter } })
      else { return false }
      return first.isLowercase || text.count == 1 || text.contains(where: \.isLowercase)
    }

    private static func isErrorType(_ text: Substring) -> Bool {
      text.count <= 40 && text.first?.isUppercase == true && text.hasSuffix("Error")
        && text.allSatisfy { $0.isASCII && $0.isLetter }
    }

    private static func isModule(_ text: Substring) -> Bool {
      let parts = text.components(separatedBy: "::")
      return parts.count > 1
        && parts.allSatisfy { part in
          !part.isEmpty && part.allSatisfy { $0.isASCII && ($0.isLetter || $0 == "_") }
        }
    }

    private static func isNumber(_ text: Substring) -> Bool {
      var digits = text.first == "-" ? text.dropFirst() : text
      if let unit = units.first(where: {
        digits.hasSuffix($0) && digits.dropLast($0.count).last?.isNumber == true
      }) {
        digits = digits.dropLast(unit.count)
      }
      let parts = digits.split(separator: ".", omittingEmptySubsequences: false)
      return digits.count < 16 && parts.count <= 2
        && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }
    }

    private static func isDevice(_ text: Substring) -> Bool {
      (6...20).contains(text.count)
        && text.allSatisfy { $0.isASCII && ($0.isUppercase || $0.isNumber) }
    }

    private static func isIdentifier(_ text: Substring) -> Bool {
      guard let sigil = text.first, "@!$".contains(sigil), text.count > 1,
        text.dropFirst().allSatisfy({
          $0.isASCII && ($0.isLetter || $0.isNumber || "._=-/+:".contains($0))
        })
      else { return false }
      let hasServer = text.contains(":")
      return sigil == "@" ? hasServer : hasServer || text.count >= 18
    }

    private static func matrixURL(_ text: Substring) -> String? {
      let path = text.prefix { $0 != "?" }
      var segments = path.split(separator: "/", omittingEmptySubsequences: false)
      let first: Int
      if path.hasPrefix("https://") || path.hasPrefix("http://") {
        first = 3
      } else if path.hasPrefix("/") {
        first = 1
      } else {
        return nil
      }
      guard segments.count > first,
        ["_matrix", "_synapse", "_twake"].contains(segments[first]),
        first == 1 || !segments[2].contains("@")
      else { return nil }
      for position in first..<segments.count where !isAPISegment(segments[position]) {
        segments[position] = Substring(mark)
      }
      return segments.joined(separator: "/")
    }

    private static func isAPISegment(_ segment: Substring) -> Bool {
      if segment.isEmpty { return true }
      let decoded = segment.removingPercentEncoding.map { Substring($0) } ?? segment
      if isIdentifier(decoded) { return true }
      if ["v1", "v3", "v4", "r0"].contains(segment) { return true }
      let isDotted = ["m.", "org.", "im.", "io.", "app."].contains(where: segment.hasPrefix)
      return segment.allSatisfy {
        $0.isASCII && ($0.isLowercase || $0 == "_" || (isDotted && ($0 == "." || $0.isNumber)))
      }
    }

    private static func maskingGroups(_ text: String) -> String {
      var pieces = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
      func isGroup(_ piece: String) -> Bool {
        piece.count == 4 && piece.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
      }
      var start = 0
      while start < pieces.count {
        var end = start
        while end < pieces.count, isGroup(pieces[end]) { end += 1 }
        if end - start >= 3 {
          for position in start..<end { pieces[position] = mark }
        }
        start = max(end, start + 1)
      }
      return pieces.joined(separator: " ")
    }
  }
}
