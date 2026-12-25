import Foundation

public enum TextMatch {
  private static let locale = Locale(identifier: "en_US_POSIX")

  public static func contains(_ text: String, query: String) -> Bool {
    let needle = fold(query)
    guard !needle.isEmpty else { return true }
    return fold(text).contains(needle)
  }

  public static func fold(_ text: String) -> String {
    text
      .replacingOccurrences(of: "đ", with: "d")
      .replacingOccurrences(of: "Đ", with: "d")
      .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: locale)
      .replacingOccurrences(of: "œ", with: "oe")
      .replacingOccurrences(of: "æ", with: "ae")
      .replacingOccurrences(of: "’", with: "'")
  }
}
