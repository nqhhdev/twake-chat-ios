import CoreText
import Domain
import Foundation
import Observation

@MainActor
@Observable
final class EmojiLibrary {
  static let shared = EmojiLibrary(read: { bundled() })

  private(set) var catalog: EmojiCatalog?
  @ObservationIgnored private var loading: Task<EmojiCatalog, Never>?
  @ObservationIgnored private let read: @Sendable () -> EmojiCatalog

  init(read: @escaping @Sendable () -> EmojiCatalog) {
    self.read = read
  }

  func load() async {
    let read = read
    let task = loading ?? Task.detached(priority: .userInitiated) { read() }
    loading = task
    let loaded = await task.value
    if catalog == nil { catalog = loaded }
  }

  func loadIfNeeded() {
    guard catalog == nil else { return }
    Task { await load() }
  }

  nonisolated static func bundled() -> EmojiCatalog {
    let language = Bundle.main.preferredLocalizations.first?.prefix(2)
    let catalog = try? EmojiCatalog.load(language: language.map(String.init) ?? "en")
    return catalog?.limited(isDrawable: isDrawable) ?? EmojiCatalog(emojis: [])
  }

  nonisolated static func isDrawable(_ emoji: String) -> Bool {
    let font = CTFontCreateWithName("AppleColorEmoji" as CFString, 32, nil)
    let text = NSAttributedString(
      string: emoji,
      attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
    let line = CTLineCreateWithAttributedString(text)
    let runs = CTLineGetGlyphRuns(line) as! [CTRun]
    guard runs.count == 1, let run = runs.first, CTRunGetGlyphCount(run) == 1
    else { return false }
    var glyph = CGGlyph()
    CTRunGetGlyphs(run, CFRange(location: 0, length: 1), &glyph)
    let attributes = CTRunGetAttributes(run) as NSDictionary
    guard glyph != 0, let used = attributes[kCTFontAttributeName as String] else { return false }
    let name = CTFontCopyPostScriptName(used as! CTFont) as String
    return name.contains("AppleColorEmoji")
  }
}
