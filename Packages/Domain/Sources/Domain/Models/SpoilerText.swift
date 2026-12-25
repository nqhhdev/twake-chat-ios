import Foundation

extension AttributedString {
  public var spoilerFreeText: String {
    runs[SpoilerAttribute.self].map { hidden, range in
      hidden == true ? localized("Spoiler") : String(self[range].characters)
    }.joined()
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
    if case .file = body { return body.plainText }
    guard let formatted, formatted.hasSpoiler else { return body.plainText }
    return formatted.spoilerFreeText
  }
}
