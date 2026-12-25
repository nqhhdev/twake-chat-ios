import Foundation

public struct Emoji: Sendable, Equatable, Identifiable {
  public enum Category: String, Sendable, CaseIterable {
    case people, nature, food, travel, activities, objects, symbols, flags
  }

  public enum SkinTone: Int, Sendable, CaseIterable {
    case standard, light, mediumLight, medium, mediumDark, dark
  }

  public let character: String
  public let version: Int
  public let category: Category
  public let shortcode: String
  public let name: String
  let toned: [String]
  let toneVersion: Int
  let searchText: String

  public var id: String { character }
  public var hasSkinTones: Bool { !toned.isEmpty }

  public init(
    character: String, version: Int, category: Category, shortcode: String, name: String,
    keywords: [String] = [], toned: [String] = [], toneVersion: Int = 0
  ) {
    self.character = character
    self.version = version
    self.category = category
    self.shortcode = shortcode
    self.name = name
    self.toned = toned
    self.toneVersion = toneVersion
    let typed = EmojiShortcode.all.filter { $0.emoji == character }.map(\.shortcode)
    searchText = TextMatch.fold(([name, shortcode] + typed + keywords).joined(separator: "\n"))
  }

  public static func canonicalKey(_ key: String) -> String {
    let scalars = Array(key.unicodeScalars)
    guard scalars.count == 2, scalars[1] == "\u{FE0F}", scalars[0].properties.isEmojiPresentation
    else { return key }
    return String(Character(scalars[0]))
  }

  public static func skinTone(of key: String) -> SkinTone {
    let modifier = key.unicodeScalars.first { (0x1F3FB...0x1F3FF).contains($0.value) }
    return modifier.flatMap { SkinTone(rawValue: Int($0.value) - 0x1F3FA) } ?? .standard
  }

  public func character(in tone: SkinTone) -> String {
    let index = tone.rawValue - 1
    return toned.indices.contains(index) ? toned[index] : character
  }

  var withoutSkinTones: Emoji {
    Emoji(copying: self, toned: [])
  }

  private init(copying emoji: Emoji, toned: [String]) {
    character = emoji.character
    version = emoji.version
    category = emoji.category
    shortcode = emoji.shortcode
    name = emoji.name
    self.toned = toned
    toneVersion = emoji.toneVersion
    searchText = emoji.searchText
  }
}
