import Domain
import Testing

struct MessageSplitterTests {
  private let splitter = MessageSplitter()

  private func texts(_ text: String, _ splitter: MessageSplitter = MessageSplitter()) -> [String] {
    splitter.split(text).map(\.text)
  }

  @Test func theLimitIsTheLastLengthSentAsOne() {
    #expect(texts(String(repeating: "a", count: 4096)).count == 1)
    #expect(
      texts(String(repeating: "a", count: 4097)).map(\.count) == [4096, 1])
  }

  @Test func aShortTextIsKeptAsItIs() {
    #expect(texts("  hello\n\n") == ["  hello\n\n"])
  }

  @Test func anEmojiFamilyIsNeverCut() {
    let family = "👨‍👩‍👧‍👦"
    let parts = texts(String(repeating: family, count: 500))
    #expect(parts.count == 2)
    #expect(parts.joined() == String(repeating: family, count: 500))
    #expect(parts.allSatisfy { $0.utf16.count <= 4096 && $0.allSatisfy { String($0) == family } })
  }

  @Test func aNewlineNearTheLimitIsPreferredToASpace() {
    let first = String(repeating: "a", count: 3900)
    let second = String(repeating: "b", count: 100) + " " + String(repeating: "c", count: 300)
    #expect(texts(first + "\n" + second) == [first, second])
  }

  @Test func aSpaceIsPreferredToCuttingAWord() {
    let first = String(repeating: "a", count: 4000)
    let second = String(repeating: "b", count: 200)
    #expect(texts(first + " " + second) == [first, second])
  }

  @Test func aFenceIsClosedAndReopenedWithItsLanguage() {
    let code = Array(repeating: "let value = 1", count: 400).joined(separator: "\n")
    let parts = texts("```swift\n" + code + "\n```\nafter")
    #expect(parts.count == 2)
    #expect(parts.allSatisfy { $0.hasPrefix("```swift\n") && $0.utf16.count <= 4096 })
    #expect(parts[0].hasSuffix("\n```"))
    #expect(parts[1].hasSuffix("\n```\nafter"))
    let lines = parts.joined(separator: "\n").split(separator: "\n")
    #expect(lines.filter { $0 == "let value = 1" }.count == 400)
  }

  @Test func aQuoteCutInsideALineStaysAQuote() {
    let parts = texts("> " + String(repeating: "word ", count: 1000))
    #expect(parts.count == 2)
    #expect(parts.allSatisfy { $0.hasPrefix("> ") })
  }

  @Test func anIndentedListItemThatStartsAPartIsNotReadAsCode() {
    let first = "- " + String(repeating: "a", count: 4000)
    let parts = texts(first + "\n    - " + String(repeating: "b", count: 200))
    #expect(parts.count == 2)
    #expect(parts[1].hasPrefix("- b"))
  }

  @Test(arguments: [
    "[Alice Martin](https://matrix.to/#/@alice:example.org)",
    "https://example.org/a/very/long/path?with=query",
    ":party_parrot:",
  ])
  func aLinkOrAnEmoteIsNotCut(_ atom: String) {
    let parts = texts(String(repeating: "a", count: 4090) + atom)
    #expect(parts.count == 2)
    #expect(parts[1] == atom)
  }

  @Test func aPickedNameWithASpaceIsNotCut() {
    let text = String(repeating: "a", count: 4089) + " @Alice Martin"
    let parts = texts(text, MessageSplitter(mentions: ["@Alice Martin": 120]))
    #expect(parts.last == "@Alice Martin")
  }

  @Test func aSpoilerCutInTwoStaysHidden() {
    let parts = texts("||" + String(repeating: "secret ", count: 700) + "||")
    #expect(parts.count == 2)
    #expect(parts.allSatisfy { $0.hasPrefix("||") && $0.hasSuffix("||") })
  }

  @Test func theRemainderIsWhatWasNotSentYet() {
    let text = String(repeating: "a", count: 4000) + "\n" + String(repeating: "b", count: 5000)
    let parts = splitter.split(text)
    #expect(parts.count == 3)
    #expect(parts[0].remainder == text)
    #expect(parts[1].remainder == String(repeating: "b", count: 5000))
    #expect(splitter.split(parts[1].remainder).map(\.text) == parts.dropFirst().map(\.text))
  }

  @Test(arguments: ["ệ", "漢", "👍", "\"", "&", "<", "\n", "\u{1B}", "*a* ", "- a\n"])
  func noPartCanOutgrowTheServersEvent(_ unit: String) {
    let parts = splitter.split("x" + String(repeating: unit, count: 6000) + "x")
    #expect(parts.allSatisfy { $0.text.utf16.count <= 4096 && splitter.fits($0.text) })
  }

  @Test func aLongFenceLineIsNotRepeatedInEveryPart() {
    let info = "swift " + String(repeating: "x", count: 14_000)
    let text = "```" + info + "\n" + String(repeating: "let a = 1\n", count: 800) + "```"
    let parts = splitter.split(text)
    #expect(parts.count < 10)
    #expect(parts.allSatisfy { splitter.fits($0.text) })
  }

  @Test(arguments: ["> ", "`", "~", "["])
  func aLongRunOfOneMarkStaysBounded(_ mark: String) {
    let text = String(repeating: mark, count: 4000) + "\n" + String(repeating: "word ", count: 2000)
    let parts = splitter.split(text)
    #expect(parts.count <= text.utf16.count / 500 + 2)
    #expect(parts.allSatisfy { splitter.fits($0.text) })
  }

  @Test func oneHugeCharacterIsStillCutUnderTheLimit() {
    let text = "a" + String(repeating: "\u{301}", count: 20_000)
    let parts = splitter.split(text)
    #expect(parts.allSatisfy { $0.text.utf16.count <= 4096 })
    #expect(parts.map(\.source).joined() == text)
  }

  @Test(.timeLimit(.minutes(1)), arguments: ["[", "[](", "](", "||", ":a"])
  func unfinishedMarkupIsReadInLinearTime(_ unit: String) {
    let parts = splitter.split(String(repeating: unit, count: 40_000))
    #expect(parts.allSatisfy { $0.text.utf16.count <= 4096 })
  }

  @Test(arguments: 0..<60)
  func randomTextIsCoveredOnceWithinTheLimits(_ seed: Int) {
    var random = SeededNumbers(state: UInt64(seed) &+ 1)
    let pieces = [
      "a", "word ", " ", "\n", "\n\n", "```", "```swift\n", "~~~", "> ", "- ", "    ", "||", "`",
      "[", "](",
      ")", "https://", ":a:", "👨‍👩‍👧‍👦", "ệ", "\u{301}", "\r\n", "\u{1B}", "\"", "<", "*",
    ]
    var text = ""
    let length = Int.random(in: 1...9000, using: &random)
    while text.utf16.count < length {
      let piece = pieces.randomElement(using: &random) ?? "a"
      text += String(repeating: piece, count: Int.random(in: 1...40, using: &random))
    }
    let parts = splitter.split(text)
    #expect(parts.map(\.source).joined() == text[...])
    #expect(parts.count <= text.utf16.count / 500 + 2)
    #expect(parts.allSatisfy { $0.text.utf16.count <= 4096 && splitter.fits($0.text) })
    #expect(parts.allSatisfy { !$0.source.isEmpty })
  }

  @Test func manyEmotesAreSplitBeforeTheirPicturesOutgrowAnEvent() {
    let splitter = MessageSplitter(emotes: ["a": 200])
    let text = String(repeating: ":a: ", count: 900)
    #expect(splitter.split(text).count > 1)
    #expect(splitter.split(text).allSatisfy { splitter.fits($0.text) })
    #expect(self.splitter.split(text).count == 1)
  }
}

private struct SeededNumbers: RandomNumberGenerator {
  var state: UInt64

  mutating func next() -> UInt64 {
    state ^= state << 13
    state ^= state >> 7
    state ^= state << 17
    return state
  }
}
