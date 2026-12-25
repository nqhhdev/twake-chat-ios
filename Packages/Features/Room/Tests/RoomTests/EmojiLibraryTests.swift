import Domain
import Foundation
import Synchronization
import Testing

@testable import Room

@MainActor
struct EmojiLibraryTests {
  private final class Reads: Sendable {
    let count = Mutex(0)
  }

  @Test func theCatalogIsReadOnceOffTheMainActor() async {
    let reads = Reads()
    let library = EmojiLibrary {
      #expect(!Thread.isMainThread)
      reads.count.withLock { $0 += 1 }
      return EmojiCatalog(emojis: [])
    }
    #expect(library.catalog == nil)
    #expect(reads.count.withLock { $0 } == 0)
    async let first: Void = library.load()
    async let second: Void = library.load()
    _ = await (first, second)
    await library.load()
    #expect(library.catalog != nil)
    #expect(reads.count.withLock { $0 } == 1)
  }

  @Test func theSystemFontDecidesWhatIsDrawn() {
    #expect(EmojiLibrary.isDrawable("🦊"))
    #expect(EmojiLibrary.isDrawable("\u{2764}\u{FE0F}"))
    #expect(EmojiLibrary.isDrawable("👍\u{1F3FD}"))
    #expect(EmojiLibrary.isDrawable("🇻🇳"))
    #expect(!EmojiLibrary.isDrawable("\u{10FFFD}"))
    #expect(!EmojiLibrary.isDrawable("🦊\u{200D}🦊"))
  }

  @Test func theBundledCatalogKeepsWhatThisSystemDraws() {
    let catalog = EmojiLibrary.bundled()
    #expect(catalog.emoji(for: "🦊") != nil)
    #expect(catalog.emojis.count > 1800)
  }

  @Test func theHeartOfThePickerIsTheHeartOfTheQuickBar() {
    let heart = EmojiLibrary.bundled().emoji(for: "❤")?.character
    #expect(heart == RoomViewModel.quickReactions[1])
    #expect(heart == "\u{2764}\u{FE0F}")
  }

  @Test func aSkinToneIsShownOnItsHand() {
    #expect(Emoji.SkinTone.standard.sample == "✋")
    #expect(Emoji.SkinTone.medium.sample == "✋\u{1F3FD}")
  }

  @Test func anOldStarIsOneRecentWithTheNewOne() async {
    let bar = RoomViewModel.reactionBar(recents: ["\u{2B50}\u{FE0F}", "\u{2B50}"])
    #expect(bar.filter { $0.unicodeScalars.first == "\u{2B50}" } == ["\u{2B50}"])
  }

  @Test func aTonedEmojiIsSpokenWithItsTone() {
    #expect(EmojiPicker.spokenName("thumbs up", of: "👍") == "thumbs up")
    #expect(
      EmojiPicker.spokenName("thumbs up", of: "👍\u{1F3FD}")
        == "thumbs up, \(Emoji.SkinTone.medium.title)")
  }
}
