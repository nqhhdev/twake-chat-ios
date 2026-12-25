import Foundation

public struct MessageSplitter: Sendable {
  public static let maxUnits = 4096
  public static let maxBytes = 40_000
  public static let maxEditBytes = 23_000

  public struct Part: Sendable, Equatable {
    public let text: String
    public let remainder: String

    public init(text: String, remainder: String) {
      self.text = text
      self.remainder = remainder
    }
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
    let whole = [Part(text: text, remainder: text)]
    let units = text.utf16.count
    if units <= Self.maxUnits, fits(text) { return whole }
    let scan = Scan(text, mentions: mentions, emotes: emotes)
    var parts: [Part] = []
    var start = 0
    while start < scan.count {
      let prefix = scan.prefix(at: start)
      let end = scan.end(from: start, prefix: prefix)
      var body = String(scan.characters[start..<end])
      if start == 0 || prefix.isEmpty { body = Self.withoutListIndent(body) }
      let closer = end < scan.count ? scan.closer(at: end) : ""
      if end < scan.count {
        body = scan.isInFence(end) ? Self.droppingLastNewline(body) : Self.trimmingEnd(body)
      }
      if !body.allSatisfy(\.isWhitespace) {
        let rest = String(scan.characters[start...])
        parts.append(
          Part(text: prefix + body + closer, remainder: start == 0 ? text : prefix + rest))
      }
      start = end
      while start < scan.count, !scan.isInFence(start), let next = scan.blankLineEnd(from: start) {
        start = next
      }
    }
    return parts.isEmpty ? whole : parts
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
  let quote: String
  let marker: String
  let info: String
  let content: Range<Int>
}

private struct Scan {
  let characters: [Character]
  let count: Int
  private(set) var units: [Int]
  private(set) var bytes: [Int]
  private var isUncuttable: [Bool]
  private var fences: [Fence] = []
  private var spoilers: [Range<Int>] = []
  private var lineStarts: [Int] = [0]

  init(_ text: String, mentions: [String: Int], emotes: [String: Int]) {
    characters = Array(text)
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

  private mutating func protect(
    _ text: String, mentions: [String: Int], emotes: [String: Int], extra: inout [Int]
  ) {
    var positions: [String.Index: Int] = [:]
    var index = text.startIndex
    for position in 0..<count {
      positions[index] = position
      index = text.index(after: index)
    }
    positions[text.endIndex] = count

    func range(_ found: Range<String.Index>) -> Range<Int>? {
      guard let lower = positions[found.lowerBound], let upper = positions[found.upperBound]
      else { return nil }
      return lower..<upper
    }
    let links = text.matches(of: /\[[^\]\n]*\]\([^)\s]*\)/).map(\.range)
    let addresses = text.matches(of: /(?:(?:https?|ftp|matrix|mxc):\/\/|www\.|mailto:)\S+/)
      .map(\.range)
    let code = text.matches(of: /`[^`\n]+`/).map(\.range)
    for found in links + addresses + code {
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

  private func fence(at position: Int) -> Fence? {
    fences.first { $0.content.contains(position) && position > $0.content.lowerBound }
  }

  func isInFence(_ position: Int) -> Bool { fence(at: position) != nil }

  private func isInSpoiler(_ position: Int) -> Bool {
    spoilers.contains { $0.lowerBound < position && position < $0.upperBound }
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
      let opener = fence.quote + fence.marker + fence.info + "\n"
      return isMidLine(position) ? opener + fence.quote : opener
    }
    var prefix = ""
    if isMidLine(position) {
      let start = lineStart(of: position)
      let quote = Self.quote(of: String(characters[start..<position]))
      if quote.count < position - start { prefix = quote }
    }
    return isInSpoiler(position) ? prefix + "||" : prefix
  }

  func closer(at position: Int) -> String {
    if let fence = fence(at: position) { return "\n" + fence.quote + fence.marker }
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
