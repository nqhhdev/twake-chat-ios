import Testing

@testable import Domain

@Suite struct EmojiCatalogTests {
  private func characters(_ sections: [EmojiCatalog.Section]) -> [String] {
    sections.flatMap(\.emojis).map(\.character)
  }

  @Test(arguments: [("en", "cat"), ("fr", "chat"), ("vi", "mèo"), ("vi", "meo"), ("vi", "MÈO")])
  func findsTheCatInTheLanguageOfTheApp(language: String, query: String) throws {
    let catalog = try EmojiCatalog.load(language: language)
    #expect(characters(catalog.search(query)).contains("🐱"))
  }

  @Test func findsByShortcodeAlsoWithColons() throws {
    let catalog = try EmojiCatalog.load(language: "fr")
    #expect(characters(catalog.search(":fox:")).contains("🦊"))
    #expect(characters(catalog.search("rofl")) == ["🤣"])
    #expect(catalog.search("zzzz").isEmpty)
    #expect(catalog.search("  ") == catalog.sections)
  }

  @Test func resultsKeepTheOrderOfTheGroups() throws {
    let catalog = try EmojiCatalog.load(language: "en")
    let order = characters(catalog.sections)
    let found = characters(catalog.search("heart"))
    #expect(found == order.filter(found.contains))
    #expect(catalog.sections.map(\.category) == Emoji.Category.allCases)
  }

  @Test(arguments: EmojiCatalog.languages)
  func everyEmojiIsThereOnceWithAName(language: String) throws {
    let catalog = try EmojiCatalog.load(language: language)
    let all = catalog.emojis.map(\.character)
    let shortcodes = catalog.emojis.map(\.shortcode).filter { !$0.isEmpty }
    #expect(all.count > 1800)
    #expect(Set(all).count == all.count)
    #expect(Set(shortcodes).count == shortcodes.count)
    #expect(catalog.emojis.allSatisfy { !$0.name.isEmpty })
  }

  @Test func anUnknownLanguageReadsAsEnglish() throws {
    #expect(try EmojiCatalog.load(language: "de").emoji(for: "🦊")?.name == "fox")
  }

  @Test func aSkinToneChangesTheKeyOnlyWhereItExists() throws {
    let catalog = try EmojiCatalog.load(language: "en")
    let thumb = try #require(catalog.emoji(for: "👍"))
    #expect(thumb.character(in: .standard) == "👍")
    #expect(thumb.character(in: .medium) == "👍\u{1F3FD}")
    #expect(catalog.emoji(for: "👍\u{1F3FF}")?.character == "👍")
    let fox = try #require(catalog.emoji(for: "🦊"))
    #expect(fox.character(in: .dark) == "🦊")
  }

  @Test func theKeysAreFullyQualifiedAsElementSendsThem() throws {
    let catalog = try EmojiCatalog.load(language: "en")
    #expect(catalog.emoji(for: "❤")?.character == "\u{2764}\u{FE0F}")
    #expect(catalog.emoji(for: "✌️")?.character == "\u{270C}\u{FE0F}")
    #expect(catalog.emoji(for: "☝")?.character(in: .light) == "\u{261D}\u{1F3FB}")
    #expect(catalog.emoji(for: "👍")?.character == "\u{1F44D}")
  }

  @Test func versionsTheSystemCannotDrawAreLeftOut() {
    let catalog = EmojiCatalog(emojis: [
      Emoji(character: "a", version: 10, category: .people, shortcode: "a", name: "a"),
      Emoji(
        character: "b", version: 10, category: .people, shortcode: "b", name: "b", toned: ["b1"],
        toneVersion: 170),
      Emoji(character: "c", version: 160, category: .people, shortcode: "c", name: "c"),
      Emoji(character: "d", version: 170, category: .people, shortcode: "d", name: "d"),
    ])
    var probed: [String] = []
    let limited = catalog.limited { probe in
      probed.append(probe)
      return probe != "d"
    }
    #expect(limited.emojis.map(\.character) == ["a", "b", "c"])
    #expect(limited.emoji(for: "b")?.hasSkinTones == false)
    #expect(probed == ["d", "c"])
  }

  @Test(arguments: ["heart", "up", "s", "car", "ma"])
  func everyOwnNameComesBeforeTheCatalogInItsOldOrder(query: String) throws {
    let catalog = try EmojiCatalog.load(language: "en")
    let own = EmojiShortcode.matching(query)
    let both = EmojiShortcode.matching(query, in: catalog)
    let exact = both.first?.shortcode == query && own.first?.shortcode != query ? 1 : 0
    #expect(Array(both.dropFirst(exact).prefix(own.count)) == Array(own.prefix(both.count - exact)))
  }

  @Test func theColouredHeartsStayWithTheCatalog() throws {
    let catalog = try EmojiCatalog.load(language: "en")
    #expect(
      EmojiShortcode.matching("heart", in: catalog).map(\.shortcode) == [
        "heart", "heart_eyes", "heart_hands", "kissing_heart", "orange_heart", "yellow_heart",
        "green_heart", "blue_heart",
      ])
    #expect(EmojiShortcode.matching("up", in: catalog).map(\.shortcode).contains("point_up"))
  }

  @Test(arguments: [
    ("coeur", "cœur"), ("oeil", "œil"), ("soeur", "sœur"), ("boeuf", "bœuf"), ("COEUR", "Cœur"),
    ("d'", "d’"),
  ])
  func aPlainSpellingFindsWhatTheFrenchOneFinds(plain: String, french: String) throws {
    let catalog = try EmojiCatalog.load(language: "fr")
    #expect(!catalog.search(plain).isEmpty)
    #expect(catalog.search(plain) == catalog.search(french))
  }

  @Test func ligaturesAndApostrophesMatchEitherWay() {
    #expect(TextMatch.contains("Sœur Lætitia", query: "soeur laetitia"))
    #expect(TextMatch.contains("Soeur", query: "sœur"))
    #expect(TextMatch.contains("L’ŒUVRE", query: "l'oeuvre"))
    #expect(TextMatch.contains("l'eau", query: "l’eau"))
  }

  @Test func anOldRecentTakesTheCatalogForm() throws {
    let catalog = try EmojiCatalog.load(language: "en")
    let star = try #require(catalog.emoji(for: "⭐")?.character)
    #expect(Emoji.canonicalKey("\u{2B50}\u{FE0F}") == star)
    #expect(Emoji.canonicalKey("\u{2764}\u{FE0F}") == "\u{2764}\u{FE0F}")
    #expect(Emoji.canonicalKey("👍") == "👍")
    #expect(Emoji.canonicalKey("+1") == "+1")
  }

  @Test func theSkinToneIsReadFromAKey() {
    #expect(Emoji.skinTone(of: "👍") == .standard)
    #expect(Emoji.skinTone(of: "👍\u{1F3FB}") == .light)
    #expect(Emoji.skinTone(of: "👍\u{1F3FF}") == .dark)
  }

  @Test func shortcodesReadTheCatalogAfterTheOwnNames() throws {
    let catalog = try EmojiCatalog.load(language: "en")
    #expect(EmojiShortcode.matching("fox", in: catalog).first?.emoji == "🦊")
    #expect(EmojiShortcode.matching("fox").isEmpty)
    #expect(EmojiShortcode.matching("cat", in: catalog).first?.emoji == "🐱")
    #expect(
      EmojiShortcode.suggestions(for: ":smi", in: catalog).prefix(2).map(\.shortcode)
        == ["smiley", "smile"])
    #expect(EmojiShortcode.matching("e", in: catalog).count == EmojiShortcode.limit)
  }
}
