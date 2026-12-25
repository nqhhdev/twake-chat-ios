import Foundation

public struct EmojiCatalog: Sendable, Equatable {
  public struct Section: Sendable, Equatable, Identifiable {
    public let category: Emoji.Category
    public let emojis: [Emoji]

    public var id: Emoji.Category { category }
  }

  public static let languages = ["en", "fr", "vi"]

  public let emojis: [Emoji]
  public let sections: [Section]
  private let indexes: [String: Int]

  public init(emojis: [Emoji]) {
    self.emojis = emojis
    sections = Self.grouped(emojis)
    var indexes: [String: Int] = [:]
    for (index, emoji) in emojis.enumerated() {
      for key in [emoji.character] + emoji.toned {
        indexes[Self.unqualified(key)] = index
      }
    }
    self.indexes = indexes
  }

  public func emoji(for key: String) -> Emoji? {
    indexes[Self.unqualified(key)].map { emojis[$0] }
  }

  public func search(_ query: String) -> [Section] {
    let needle = TextMatch.fold(
      query.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ":"))))
    guard !needle.isEmpty else { return sections }
    return Self.grouped(
      emojis.filter { $0.searchText.contains(needle) || $0.character == query })
  }

  public func limited(isDrawable: (String) -> Bool) -> EmojiCatalog {
    var newest = Int.max
    for version in Set(emojis.flatMap { [$0.version, $0.toneVersion] }).sorted(by: >) {
      let added = emojis.filter { $0.version == version }
      let plain = added.first { !$0.character.unicodeScalars.contains("\u{200D}") }
      guard let probe = (plain ?? added.first)?.character else { continue }
      if isDrawable(probe) {
        newest = version
        break
      }
    }
    return EmojiCatalog(
      emojis: emojis.filter { $0.version <= newest }
        .map { $0.toneVersion <= newest ? $0 : $0.withoutSkinTones })
  }

  public static func load(language: String) throws -> EmojiCatalog {
    let language = languages.contains(language) ? language : "en"
    return try EmojiCatalog(
      table: resource("emoji"), annotations: resource("annotations-\(language)"))
  }

  init(table: String, annotations: String) {
    let rows = table.split(separator: "\n")
    let notes = annotations.split(separator: "\n")
    let emojis: [Emoji] = zip(rows, notes).compactMap { row, note in
      let fields = row.split(separator: "\t", omittingEmptySubsequences: false)
      let texts = note.split(separator: "\t", omittingEmptySubsequences: false)
      guard fields.count == 6, texts.count == 2, let version = Int(fields[1]),
        let category = Emoji.Category(rawValue: String(fields[2])), let toneVersion = Int(fields[5])
      else { return nil }
      return Emoji(
        character: String(fields[0]), version: version, category: category,
        shortcode: String(fields[3]), name: String(texts[0]),
        keywords: texts[1].split(separator: "|").map(String.init),
        toned: fields[4].split(separator: " ").map(String.init), toneVersion: toneVersion)
    }
    self.init(emojis: emojis)
  }

  private static func resource(_ name: String) throws -> String {
    guard
      let url = Bundle.module.url(forResource: name, withExtension: "tsv", subdirectory: "Emoji")
    else { throw CocoaError(.fileNoSuchFile) }
    return try String(contentsOf: url, encoding: .utf8)
  }

  private static func grouped(_ emojis: [Emoji]) -> [Section] {
    let groups = Dictionary(grouping: emojis, by: \.category)
    return Emoji.Category.allCases.compactMap { category in
      groups[category].map { Section(category: category, emojis: $0) }
    }
  }

  private static func unqualified(_ key: String) -> String {
    String(String.UnicodeScalarView(key.unicodeScalars.filter { $0 != "\u{FE0F}" }))
  }
}
