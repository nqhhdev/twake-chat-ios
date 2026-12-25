import Foundation

public struct MessageSplitter: Sendable {
  public static let maxUnits = 4096
  public static let maxBytes = 40_000
  public static let maxEditBytes = 23_000

  public struct Part: Sendable, Equatable {
    public let text: String
    public internal(set) var source: Substring
    let prefix: String
    let tail: Substring

    public var remainder: String { prefix + tail }
  }

  private let mentions: [String: Int]
  private let emotes: [String: Int]

  public init(mentions: [String: Int] = [:], emotes: [String: Int] = [:]) {
    self.mentions = mentions
    self.emotes = emotes
  }

  public func fits(_ text: String, maxBytes: Int = Self.maxBytes) -> Bool {
    guard text.utf16.count <= Self.maxUnits else { return false }
    let scan = Scan(text, mentions: mentions, emotes: emotes)
    return scan.bytes[scan.count] <= maxBytes
  }

  public func split(_ text: String) -> [Part] {
    let whole = [Part(text: text, source: text[...], prefix: "", tail: text[...])]
    if fits(text) { return whole }
    let scan = Scan(text, mentions: mentions, emotes: emotes)
    var parts: [Part] = []
    var start = 0
    var index = text.startIndex
    var covered = text.startIndex
    while start < scan.count {
      let prefix = scan.prefix(at: start)
      let end = scan.end(from: start, prefix: prefix)
      var body = String(scan.characters[start..<end])
      if start == 0 || prefix.isEmpty { body = Self.withoutListIndent(body) }
      let closer = end < scan.count ? scan.closer(at: end) : ""
      if end < scan.count {
        body = scan.isInFence(end) ? Self.droppingLastNewline(body) : Self.trimmingEnd(body)
      }
      var next = end
      while next < scan.count, !scan.isInFence(next), let after = scan.blankLineEnd(from: next) {
        next = after
      }
      let nextIndex = text.utf16.index(index, offsetBy: scan.units[next] - scan.units[start])
      if !body.allSatisfy(\.isWhitespace) {
        parts.append(
          Part(
            text: prefix + body + closer, source: text[covered..<nextIndex], prefix: prefix,
            tail: text[index...]))
        covered = nextIndex
      }
      start = next
      index = nextIndex
    }
    guard let last = parts.indices.last else { return whole }
    parts[last].source = text[parts[last].source.startIndex...]
    return parts
  }

  private static func withoutListIndent(_ body: String) -> String {
    guard body.prefixMatch(of: /[ \t]{4,}(?:[-*+]|\d{1,9}[.)])[ \t]/) != nil else { return body }
    return String(body.drop { $0 == " " || $0 == "\t" })
  }

  private static func droppingLastNewline(_ body: String) -> String {
    body.last?.isNewline == true ? String(body.dropLast()) : body
  }

  private static func trimmingEnd(_ body: String) -> String {
    var result = Substring(body)
    while result.last?.isWhitespace == true { result.removeLast() }
    return String(result)
  }
}

private struct Fence {
  static let longestMark = 16
  static let longestLanguage = 24

  let quote: String
  let marker: String
  let info: String
  let content: Range<Int>

  var reopenedQuote: String { quote.utf16.count > Self.longestMark ? "" : quote }

  var language: String {
    let word = info.drop(while: \.isWhitespace).prefix { !$0.isWhitespace }
    return word.utf16.count > Self.longestLanguage ? "" : String(word)
  }
}

private struct Scan {
  private static let longestCharacter = 1000

  let characters: [Character]
  let count: Int
  private(set) var units: [Int]
  private(set) var bytes: [Int]
  private var isUncuttable: [Bool]
  private var fences: [Fence] = []
  private var spoilers: [Range<Int>] = []
  private var lineStarts: [Int] = [0]

  init(_ text: String, mentions: [String: Int], emotes: [String: Int]) {
    characters = text.flatMap { character in
      character.utf16.count > Self.longestCharacter
        ? character.unicodeScalars.map(Character.init) : [character]
    }
    count = characters.count
    units = [0]
    bytes = [0]
    units.reserveCapacity(count + 1)
    bytes.reserveCapacity(count + 1)
    isUncuttable = Array(repeating: false, count: count + 1)
    for (index, character) in characters.enumerated() {
      units.append(units[index] + character.utf16.count)
      bytes.append(bytes[index] + Self.cost(of: character))
      if character.isNewline { lineStarts.append(index + 1) }
    }
    var extra = Array(repeating: 0, count: count)
    readFences()
    keepLinksWhole()
    protect(text, mentions: mentions, emotes: emotes, extra: &extra)
    var added = 0
    for index in 0..<count {
      added += extra[index]
      bytes[index + 1] += added
    }
  }

  private static func cost(of character: Character) -> Int {
    var cost = 0
    for scalar in character.unicodeScalars {
      switch scalar {
      case "\n", "\r": cost += 16
      case "\t": cost += 3
      case "\"": cost += 8
      case "\\": cost += 4
      case "&": cost += 6
      case "<", ">": cost += 5
      case "|": cost += 13
      case "*", "_", "~", "`", "-", "#": cost += 7
      default:
        if scalar.value < 0x20 {
          cost += 12
        } else {
          cost += 2 * UTF8.width(scalar)
        }
      }
    }
    return cost
  }

  private mutating func keepLinksWhole() {
    var open: Int?
    var failedUpTo = 0
    var index = 0
    while index < count {
      let character = characters[index]
      if character.isNewline {
        open = nil
      } else if character == "[" {
        open = open ?? index
      } else if character == "]" {
        if let start = open, index + 2 < count, characters[index + 1] == "(",
          index + 2 >= failedUpTo
        {
          var end = index + 2
          while end < count, characters[end] != ")", !characters[end].isWhitespace { end += 1 }
          if end < count, characters[end] == ")" {
            keepWhole(start..<(end + 1))
            index = end
          } else {
            failedUpTo = end
          }
        }
        open = nil
      }
      index += 1
    }
  }

  private mutating func protect(
    _ text: String, mentions: [String: Int], emotes: [String: Int], extra: inout [Int]
  ) {
    var positions = Array(repeating: -1, count: units[count] + 1)
    for position in 0...count { positions[units[position]] = position }

    func range(_ found: Range<String.Index>) -> Range<Int>? {
      let lower = positions[found.lowerBound.utf16Offset(in: text)]
      let upper = positions[found.upperBound.utf16Offset(in: text)]
      return lower >= 0 && upper >= lower ? lower..<upper : nil
    }
    let addresses = text.matches(of: /(?:(?:https?|ftp|matrix|mxc):\/\/|www\.|mailto:)\S+/)
      .map(\.range)
    let code = text.matches(of: /`[^`\n]+`/).map(\.range)
    for found in addresses + code {
      if let found = range(found) { keepWhole(found) }
    }
    for match in text.matches(of: /:([A-Za-z0-9_+\-.]+):/) {
      guard let found = range(match.range) else { continue }
      keepWhole(found)
      extra[found.lowerBound] += emotes[String(match.output.1)] ?? 0
    }
    for (name, cost) in mentions where !name.isEmpty {
      var from = text.startIndex
      while let match = text.range(of: name, range: from..<text.endIndex) {
        if let found = range(match) {
          keepWhole(found)
          extra[found.lowerBound] += cost
        }
        from = match.upperBound
      }
    }
    var open: Range<Int>?
    var search = text.startIndex
    while let match = text.range(of: "||", range: search..<text.endIndex) {
      search = match.upperBound
      guard let marker = range(match) else { continue }
      keepWhole(marker)
      if let opening = open, opening.upperBound < marker.lowerBound {
        spoilers.append(opening.upperBound..<marker.lowerBound)
        isUncuttable[opening.upperBound] = true
        isUncuttable[marker.lowerBound] = true
        open = nil
      } else {
        open = marker
      }
    }
  }

  private mutating func keepWhole(_ range: Range<Int>) {
    guard range.count > 1 else { return }
    for position in (range.lowerBound + 1)..<range.upperBound { isUncuttable[position] = true }
  }

  private mutating func readFences() {
    var open: (quote: String, marker: String, info: String, start: Int, content: Int)?
    for (number, start) in lineStarts.enumerated() {
      let next = number + 1 < lineStarts.count ? lineStarts[number + 1] : count
      let line = String(characters[start..<next]).trimmingCharacters(in: .newlines)
      let quote = Self.quote(of: line)
      let rest = line.dropFirst(quote.count)
      if let current = open {
        let closing = rest.drop { $0 == " " }
        if quote.filter({ $0 == ">" }) == current.quote.filter({ $0 == ">" }),
          closing.hasPrefix(current.marker),
          closing.allSatisfy({ $0 == current.marker.first || $0 == " " })
        {
          fences.append(
            Fence(
              quote: current.quote, marker: current.marker, info: current.info,
              content: current.content..<start))
          keepWhole((start - 1)..<next)
          open = nil
        }
      } else if let match = rest.wholeMatch(of: /[ ]{0,3}(```+|~~~+)(.*)/),
        match.output.1.utf16.count <= Fence.longestMark,
        !(match.output.1.hasPrefix("`") && match.output.2.contains("`"))
      {
        open = (quote, String(match.output.1), String(match.output.2), start, next)
        keepWhole(start..<min(next + 1, count))
      }
    }
    if let current = open {
      fences.append(
        Fence(
          quote: current.quote, marker: current.marker, info: current.info,
          content: current.content..<(count + 1)))
    }
  }

  private static func quote(of line: some StringProtocol) -> String {
    let text = String(line)
    guard let match = text.prefixMatch(of: /(?:[ ]{0,3}>[ ]?)+/) else { return "" }
    return String(match.output)
  }

  private static func index<Element>(
    of position: Int, in elements: [Element], range: (Element) -> Range<Int>
  ) -> Int? {
    var low = 0
    var high = elements.count
    while low < high {
      let middle = (low + high) / 2
      if range(elements[middle]).lowerBound < position { low = middle + 1 } else { high = middle }
    }
    guard low > 0, position < range(elements[low - 1]).upperBound else { return nil }
    return low - 1
  }

  private func fence(at position: Int) -> Fence? {
    Self.index(of: position, in: fences) { $0.content }.map { fences[$0] }
  }

  func isInFence(_ position: Int) -> Bool { fence(at: position) != nil }

  private func isInSpoiler(_ position: Int) -> Bool {
    Self.index(of: position, in: spoilers) { $0 } != nil
  }

  private func isMidLine(_ position: Int) -> Bool {
    position > 0 && !characters[position - 1].isNewline
  }

  private func lineStart(of position: Int) -> Int {
    var low = 0
    var high = lineStarts.count - 1
    while low < high {
      let middle = (low + high + 1) / 2
      if lineStarts[middle] <= position { low = middle } else { high = middle - 1 }
    }
    return lineStarts[low]
  }

  func prefix(at position: Int) -> String {
    guard position > 0 else { return "" }
    if let fence = fence(at: position) {
      let quote = fence.reopenedQuote
      let opener = quote + fence.marker + fence.language + "\n"
      return isMidLine(position) ? opener + quote : opener
    }
    var prefix = ""
    if isMidLine(position) {
      let start = lineStart(of: position)
      let quote = Self.quote(of: String(characters[start..<position]))
      if quote.count < position - start, quote.utf16.count <= Fence.longestMark { prefix = quote }
    }
    return isInSpoiler(position) ? prefix + "||" : prefix
  }

  func closer(at position: Int) -> String {
    if let fence = fence(at: position) { return "\n" + fence.reopenedQuote + fence.marker }
    return isInSpoiler(position) ? "||" : ""
  }

  func blankLineEnd(from start: Int) -> Int? {
    guard !isMidLine(start) else { return nil }
    var position = start
    while position < count, characters[position].isWhitespace {
      if characters[position].isNewline { return position + 1 }
      position += 1
    }
    return nil
  }

  func end(from start: Int, prefix: String) -> Int {
    let room = MessageSplitter.maxUnits - prefix.utf16.count
    let byteRoom = MessageSplitter.maxBytes - prefix.utf8.count * 2
    func fits(_ end: Int, closer: String) -> Bool {
      units[end] - units[start] + closer.utf16.count <= room
        && bytes[end] - bytes[start] + closer.utf8.count * 2 <= byteRoom
    }
    if fits(count, closer: "") { return count }
    var low = start + 1
    var high = count
    while low < high {
      let middle = (low + high + 1) / 2
      if fits(middle, closer: "") { low = middle } else { high = middle - 1 }
    }
    let furthest = low
    let near = start + (furthest - start) * 9 / 10
    func isAllowed(_ end: Int) -> Bool {
      end > start && !isUncuttable[end] && fits(end, closer: closer(at: end))
    }
    let window = stride(from: furthest, to: near, by: -1)
    if let end = window.first(where: { characters[$0 - 1].isNewline && isAllowed($0) }) {
      return end
    }
    if let end = window.first(where: { characters[$0 - 1].isWhitespace && isAllowed($0) }) {
      return end
    }
    if let end = stride(from: furthest, to: start, by: -1).first(where: isAllowed),
      end - start > (furthest - start) / 4
    {
      return end
    }
    var end = furthest
    while end > start + 1, !fits(end, closer: closer(at: end)) { end -= 1 }
    return end
  }
}
