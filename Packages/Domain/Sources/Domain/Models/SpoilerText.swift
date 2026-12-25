import Foundation

extension AttributedString {
  public func coveringSpoilers(with word: String) -> String {
    runs[SpoilerAttribute.self].map { hidden, range in
      hidden == true
        ? word : String(self[range].characters).replacing(SpoilerMark.stored, with: "")
    }.joined()
  }

  public var spoilerFreeText: String { coveringSpoilers(with: localized("Spoiler")) }

  fileprivate var linkSourceOutsideSpoilers: String {
    runs.map { run in
      if run[SpoilerAttribute.self] == true { return " " }
      if let link = run.link, link.host()?.lowercased() != "matrix.to" {
        return " \(link.absoluteString) "
      }
      return String(self[run.range].characters)
    }.joined()
  }
}

public enum SpoilerMark {
  public static let stored = "\u{1}"

  public static func localizing(_ text: String) -> String {
    text.replacing(stored, with: localized("Spoiler"))
  }
}

extension MatrixHTML {
  public static func spoilerFreeText(of html: String?) -> String? {
    guard let html, html.range(of: "data-mx-spoiler", options: .caseInsensitive) != nil else {
      return nil
    }
    let text = attributedString(from: html)
    return text.hasSpoiler ? text.spoilerFreeText : nil
  }
}

extension TimelineMessage {
  public var readableText: String? {
    markedText.map(SpoilerMark.localizing) ?? body.plainText
  }

  public var markedText: String? {
    if case .file = body { return nil }
    guard let formatted, formatted.hasSpoiler, body.plainText != nil else { return nil }
    return formatted.coveringSpoilers(with: SpoilerMark.stored)
  }

  public func linkSource(_ plain: String) -> String {
    guard let formatted, formatted.hasSpoiler else { return plain }
    return formatted.linkSourceOutsideSpoilers
  }
}
