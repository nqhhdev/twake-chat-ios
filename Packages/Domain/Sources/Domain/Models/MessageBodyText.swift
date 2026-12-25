import Foundation

extension TimelineMessage.Body {
  public var plainText: String? {
    switch self {
    case .text(let text), .emote(let text), .notice(let text), .location(let text, _): text
    case .image(let caption), .video(let caption), .audio(let caption): caption
    case .file(let name, _): name
    case .poll(let question): question
    case .sticker, .redacted, .unableToDecrypt, .unsupported: nil
    }
  }

  public var mediaCaption: String? {
    switch self {
    case .image(let caption), .video(let caption), .audio(let caption), .file(_, let caption):
      caption.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    default: nil
    }
  }
}
