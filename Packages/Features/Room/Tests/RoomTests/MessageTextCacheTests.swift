import Domain
import DomainTestSupport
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
    _ parses: Counter,
    notifications: NotificationCenter = NotificationCenter()
  ) -> MessageTextCache {
    MessageTextCache(
      parse: {
        parses.record($0)
        return MessageTextCache.parsed($0)
      },
      notifications: notifications)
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

  @Test func theFirstLinkIsFoundWithTheSharedDetectorAndNoOther() {
    #expect(MessageTextCache().detector === MatrixHTML.linkDetector)
    let blind = MessageTextCache(detector: nil, notifications: NotificationCenter())
    #expect(
      RoomContentViewModel.firstLink(in: "see https://twake.app", cache: blind) == nil)
    #expect(
      RoomContentViewModel.firstLink(in: "see https://twake.app", cache: cache(Counter()))?
        .absoluteString == "https://twake.app")
  }

  private final class Gate: Sendable {
    let started = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
  }

  private func gated(_ parses: Counter, _ gate: Gate) -> MessageTextCache {
    MessageTextCache(
      parse: {
        parses.record($0)
        if $0 == "first" {
          gate.started.signal()
          _ = gate.release.wait(timeout: .now() + 240)
        }
        return MessageTextCache.parsed($0)
      }, notifications: NotificationCenter())
  }

  private func hasStarted(_ gate: Gate) -> Bool {
    gate.started.wait(timeout: .now()) == .success
  }

  private func started(_ gate: Gate) async {
    await waitUntil { hasStarted(gate) }
  }

  @Test func aTextParsedAcrossAnEmptyingIsNotKept() async {
    let gate = Gate()
    let cache = gated(Counter(), gate)
    let load = Task { await cache.loadText(for: "first") }
    await started(gate)
    cache.removeAll()
    gate.release.signal()
    #expect(await load.value != nil)
    #expect(cache.cachedText(for: "first") == nil)
  }

  @Test func twoLoadsOfOneTextParseItOnce() async {
    let parses = Counter()
    let gate = Gate()
    let cache = gated(parses, gate)
    let one = Task { await cache.loadText(for: "first") }
    await started(gate)
    let two = Task { await cache.loadText(for: "first") }
    await waitUntil { cache.waiters(for: "first") == 2 }
    gate.release.signal()
    let texts = await (one.value, two.value)
    #expect(texts.0 != nil && texts.0 == texts.1)
    #expect(parses.all == ["first"])
  }

  @Test func aLoadNobodyWaitsForIsNotParsed() async {
    let parses = Counter()
    let gate = Gate()
    let cache = gated(parses, gate)
    let first = Task { await cache.loadText(for: "first") }
    await started(gate)
    let gone = Task { await cache.loadText(for: "gone") }
    await waitUntil { cache.waiters(for: "gone") == 1 }
    gone.cancel()
    await waitUntil { cache.waiters(for: "gone") == 0 }
    gate.release.signal()
    _ = await first.value
    #expect(await gone.value == nil)
    _ = await cache.loadText(for: "after")
    #expect(parses.all == ["first", "after"])
  }

  @Test func aHeldTextOutlivesAnEvictionAndIsNotGivenToAnotherText() {
    let cache = cache(Counter())
    let held = MessageBody.HeldText()
    let shown = cache.text(for: "**first**")
    #expect(held.text(for: "**first**", in: cache) == shown)
    cache.removeAll()
    #expect(held.text(for: "**first**", in: cache) == shown)
    #expect(held.text(for: "second", in: cache) == nil)
  }

  @Test func aShownLongRowStaysParsedAfterAMemoryWarning() {
    let cache = cache(Counter())
    let long = String(repeating: "**long** ", count: 2_000)
    _ = cache.text(for: long)
    let row = UIHostingController(rootView: MessageBody(content: .text(long), cache: cache))
    let space = CGSize(width: 300, height: CGFloat.greatestFiniteMagnitude)
    let parsed = row.sizeThatFits(in: space).height
    cache.removeAll()
    row.rootView = MessageBody(content: .text(long), isDeviceVerified: false, cache: cache)
    #expect(row.sizeThatFits(in: space).height == parsed)
  }

  @Test func aLinkHeavyPlaceholderStaysCloseToTheParsedHeight() {
    let source = String(
      repeating: "[the notes](https://docs.example.org/a/very/long/path?id=1234567890) ", count: 130
    )
    func height(_ text: Text) -> CGFloat {
      UIHostingController(rootView: text).sizeThatFits(
        in: CGSize(width: 300, height: CGFloat.greatestFiniteMagnitude)
      ).height
    }
    let parsed = height(Text(MessageTextCache.parsed(source)))
    let shown = height(Text(verbatim: MessageBody.placeholder(of: source)))
    #expect(shown < parsed * 1.5)
    #expect(height(Text(verbatim: source)) > parsed * 2)
  }

  @Test func emptyingItForgetsEveryText() {
    let cache = cache(Counter())
    _ = cache.text(for: "secret")
    cache.removeAll()
    #expect(cache.cachedText(for: "secret") == nil)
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
