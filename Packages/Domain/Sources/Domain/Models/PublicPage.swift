import Foundation

public struct PublicPage: Sendable, Equatable {
  public static let stateType = "app.twake.chat.public_page"

  public var isEnabled: Bool
  public let canChange: Bool
  public let link: URL

  public init(isEnabled: Bool, canChange: Bool, link: URL) {
    self.isEnabled = isEnabled
    self.canChange = canChange
    self.link = link
  }

  public var isShown: Bool { canChange || isEnabled }

  public static func isOffered(
    isDirect: Bool, isSpace: Bool, isKnownUnencrypted: Bool, joinRule: RoomDetails.JoinRule?,
    historyVisibility: RoomDetails.HistoryVisibility?
  ) -> Bool {
    !isDirect && !isSpace && isKnownUnencrypted && joinRule == .public
      && historyVisibility == .worldReadable
  }

  public static func link(base: URL, alias: String?, roomId: String, serverName: String?) -> URL? {
    var address = base.absoluteString
    while address.hasSuffix("/") { address.removeLast() }
    guard let reference = slug(of: alias, serverName: serverName) ?? escaped(roomId) else {
      return nil
    }
    return URL(string: address + "/b/" + reference)
  }

  private static func slug(of alias: String?, serverName: String?) -> String? {
    guard let alias, alias.hasPrefix("#"), let serverName, let colon = alias.firstIndex(of: ":"),
      alias[alias.index(after: colon)...] == serverName[...]
    else { return nil }
    let slug = String(alias[alias.index(after: alias.startIndex)..<colon])
    return slug.count <= 64 && BroadcastDraft.isValidSlug(slug) ? slug : nil
  }

  private static func escaped(_ roomId: String) -> String? {
    let unreserved = CharacterSet(
      charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.!~*'()")
    return roomId.addingPercentEncoding(withAllowedCharacters: unreserved)
  }
}
