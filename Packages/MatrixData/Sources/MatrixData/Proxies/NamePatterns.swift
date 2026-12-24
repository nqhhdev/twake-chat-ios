enum NamePatterns: Equatable {
  case any([String])
  case all([String])

  static let variedLetterLimit = 5

  init(_ query: String) {
    let parts = query.lowercased().replacingOccurrences(of: "đ", with: "d")
      .split(separator: "d", omittingEmptySubsequences: false).map(String.init)
    guard parts.count - 1 <= Self.variedLetterLimit else {
      self = .all(parts.filter { !$0.isEmpty })
      return
    }
    self = .any(
      parts.dropFirst().reduce([parts[0]]) { variants, part in
        variants.flatMap { [$0 + "d" + part, $0 + "đ" + part] }
      })
  }
}
