import Foundation

public enum TextMatch {
  public static func contains(_ text: String, query: String) -> Bool {
    let needle = fold(query)
    guard !needle.isEmpty else { return true }
    return fold(text).contains(needle)
  }

  public static func fold(_ text: String) -> String {
    String(
      text.map { character in
        let base = character == "đ" || character == "Đ" ? "d" : String(character)
        return base.folding(
          options: [.diacriticInsensitive, .caseInsensitive],
          locale: Locale(identifier: "en_US_POSIX"))
      }.joined())
  }
}
