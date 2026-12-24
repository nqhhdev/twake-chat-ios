import Domain
import Foundation
import SwiftUI
import Testing
import UIKit

@testable import Room

private final class Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var values: [String] = []

  func record(_ value: String) {
    lock.withLock { values.append(value) }
  }

  var all: [String] { lock.withLock { values } }
}

@MainActor
struct MessageTextCacheTests {
  private func cache(
    _ parses: Counter, _ scans: Counter = Counter(),
    notifications: NotificationCenter = NotificationCenter()
  ) -> MessageTextCache {
    MessageTextCache(
      parse: {
        parses.record($0)
        return MessageTextCache.parsed($0)
      },
      detect: {
        scans.record($0)
        return MessageTextCache.detectedLink(in: $0)
      }, notifications: notifications)
  }

  nonisolated private static let fixtures = [
    "see https://twake.app and www.linagora.com today",
    "[a link](https://twake.app) then https://linagora.com",
    "mail me at bob@example.com",
    "**bold** _italic_ ~~struck~~ `inline code`",
    "```\nlet x = 1 // https://twake.app\n```",
    "- first\n- second\n1. third\n> quoted",
    "||hidden|| and <span data-mx-spoiler>x</span>",
    "@alice:example.org https://matrix.to/#/@alice:example.org",
    "Xin chào, hẹn gặp ở Hà Nội. Đường dẫn: https://vi.wikipedia.org/wiki/Việt_Nam",
    "😀🎉👨‍👩‍👧",
    "unclosed **bold and [link](",
    "",
  ]

  private static func uncached(_ source: String) -> AttributedString {
    let parsed =
      (try? AttributedString(
        markdown: source,
        options: .init(
          allowsExtendedAttributes: false, interpretedSyntax: .inlineOnlyPreservingWhitespace,
          failurePolicy: .returnPartiallyParsedIfPossible)))
      ?? AttributedString(source)
    return MatrixHTML.linkingBareAddresses(parsed)
  }

  @Test(arguments: fixtures) func aCachedTextIsTheSameAsAFreshParse(source: String) {
    let cache = cache(Counter())
    #expect(cache.text(for: source) == Self.uncached(source))
    #expect(cache.text(for: source) == Self.uncached(source))
    #expect(MessageBody.plain(source) == Self.uncached(source))
  }

  @Test(arguments: fixtures) func aBackgroundParseIsTheSameAsAFreshParse(source: String) async {
    let text = await cache(Counter()).loadText(for: source)
    #expect(text == Self.uncached(source))
  }

  @Test func aFormattedTextIsShownAsTheSenderWroteIt() {
    let parses = Counter()
    let formatted = MatrixHTML.attributedString(
      from: """
        <pre><code>let x</code></pre><ul><li>one</li></ul>\
        <span data-mx-spoiler>secret</span> <a href="https://matrix.to/#/@a:b.org">A</a>
        """)
    let body = MessageBody(content: .text("x"), formatted: formatted, cache: cache(parses))
    #expect(body.shownText(of: "x") == formatted)
    #expect(parses.all.isEmpty)
  }

  @Test func scrollingBackAndForthParsesEachMessageOnce() {
    let parses = Counter()
    let shared = cache(parses)
    let sources = (0..<100).map { "message **\($0)** https://twake.app/\($0)" }
    for pass in [sources, sources.reversed(), sources] {
      for source in pass {
        _ = MessageBody(content: .text(source), cache: shared).body
      }
    }
    #expect(parses.all == sources)
  }

  @Test func anEditedTextAndALookalikeAreParsedOnTheirOwn() {
    let parses = Counter()
    let cache = cache(parses)
    let composed = "Hà Nội".precomposedStringWithCanonicalMapping
    let decomposed = composed.decomposedStringWithCanonicalMapping
    for source in ["first", "first edited", composed, decomposed] {
      #expect(
        String(cache.text(for: source).characters).unicodeScalars.elementsEqual(
          source.unicodeScalars))
    }
    #expect(parses.all.count == 4)
  }

  @Test func aLinkIsLookedUpOncePerText() {
    let scans = Counter()
    let cache = cache(Counter(), scans)
    for _ in 0..<3 {
      #expect(cache.link(in: "see https://twake.app")?.absoluteString == "https://twake.app")
      #expect(cache.link(in: "no link") == nil)
    }
    #expect(scans.all == ["see https://twake.app", "no link"])
  }

  @Test func emptyingItForgetsEveryText() {
    let parses = Counter()
    let scans = Counter()
    let cache = cache(parses, scans)
    _ = cache.text(for: "secret")
    _ = cache.link(in: "secret")
    cache.removeAll()
    #expect(cache.cachedText(for: "secret") == nil)
    _ = cache.link(in: "secret")
    #expect(scans.all.count == 2)
  }

  @Test func aMemoryWarningEmptiesIt() {
    let notifications = NotificationCenter()
    let cache = cache(Counter(), notifications: notifications)
    _ = cache.text(for: "secret")
    notifications.post(
      name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    #expect(cache.cachedText(for: "secret") == nil)
  }

  @Test func aLongTextIsParsedAwayFromTheFirstBodyPass() async {
    let parses = Counter()
    let cache = cache(parses)
    let long = String(repeating: "**long** ", count: 2_000)
    let body = MessageBody(content: .text(long), cache: cache)
    _ = body.body
    #expect(body.shownText(of: long) == nil)
    #expect(parses.all.isEmpty)
    let loaded = await cache.loadText(for: long)
    #expect(body.shownText(of: long) == loaded)
    #expect(parses.all.count == 1)
  }

  @Test func anEmoteIsResizedOncePerSourceAndSide() {
    var resizes = 0
    let cache = EmoteResizeCache { image, _ in
      resizes += 1
      return image
    }
    let first = UIImage()
    for _ in 0..<3 {
      _ = cache.image(first, of: "mxc://a", side: 22)
    }
    #expect(resizes == 1)
    _ = cache.image(first, of: "mxc://a", side: 30)
    _ = cache.image(UIImage(), of: "mxc://a", side: 22)
    #expect(resizes == 3)
    cache.removeAll()
    _ = cache.image(first, of: "mxc://a", side: 30)
    #expect(resizes == 4)
  }
}
