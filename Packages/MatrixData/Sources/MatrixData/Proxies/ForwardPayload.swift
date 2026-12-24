import Domain
import Foundation

enum ForwardPayload {
  private static let types: Set<String> = [
    "m.room.message", "m.sticker", "m.poll.start", "org.matrix.msc3381.poll.start",
  ]

  static func content(originalJSON: String?, latestEditJSON: String?) -> ForwardContent? {
    guard let original = object(originalJSON),
      let type = original["type"] as? String, types.contains(type),
      var content = original["content"] as? [String: Any], !content.isEmpty
    else { return nil }
    let relation = content["m.relates_to"] as? [String: Any]
    if let edit = object(latestEditJSON)?["content"] as? [String: Any],
      let newContent = edit["m.new_content"] as? [String: Any]
    {
      content = newContent
    }
    if relation?["m.in_reply_to"] != nil { removeQuote(from: &content) }
    content["m.relates_to"] = nil
    content["m.new_content"] = nil
    content["m.mentions"] = nil
    MediaBatch.remove(from: &content)
    guard let json = try? JSONSerialization.data(withJSONObject: content) else { return nil }
    return ForwardContent(eventType: type, json: json)
  }

  private static func object(_ json: String?) -> [String: Any]? {
    guard let json else { return nil }
    return try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
  }

  private static func removeQuote(from content: inout [String: Any]) {
    if let body = content["body"] as? String,
      body.hasPrefix("> <@") || body.hasPrefix("> * <@")
    {
      let lines = body.split(separator: "\n", omittingEmptySubsequences: false)
      let reply = lines.drop { $0.hasPrefix(">") }.drop { $0.isEmpty }
      content["body"] = reply.joined(separator: "\n")
    }
    if let html = content["formatted_body"] as? String,
      let start = html.range(of: "<mx-reply>"),
      let end = html.range(of: "</mx-reply>", options: .backwards),
      start.lowerBound < end.upperBound
    {
      content["formatted_body"] = html.replacingCharacters(
        in: start.lowerBound..<end.upperBound, with: "")
    }
  }
}
