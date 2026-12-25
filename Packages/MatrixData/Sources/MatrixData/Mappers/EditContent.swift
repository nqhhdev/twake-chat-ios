import Domain

enum EditContent: Equatable {
  struct Caption: Equatable {
    var text: String?
    var html: String?
    var userIds: [String] = []
    var mentionsRoom = false
  }

  case message(String, isEmote: Bool)
  case caption(Caption)

  static func make(_ edited: EditedMessage, emotes: [String: String] = [:]) -> EditContent {
    switch edited {
    case .text(let text): .message(text, isEmote: false)
    case .emote(let text): .message(text, isEmote: true)
    case .caption(let text): .caption(captionContent(text, emotes: emotes))
    }
  }

  private static func captionContent(_ text: String?, emotes: [String: String]) -> Caption {
    guard let text, !text.isEmpty else { return Caption() }
    var caption = Caption(
      text: text, userIds: TimelineProxy.mentionedUserIds(in: text),
      mentionsRoom: TimelineProxy.mentionsRoom(text))
    if let rich = RichMarkdown.content(text, emotes: emotes) {
      caption.text = rich.body
      caption.html = rich.html
      return caption
    }
    let html = RichMarkdown.inlineHTML(text)
    let plain = RichMarkdown.escape(text).replacingOccurrences(of: "\n", with: "<br>")
    if html != plain { caption.html = html }
    return caption
  }
}
