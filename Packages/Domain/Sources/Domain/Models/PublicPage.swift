import Foundation

public struct PublicPage: Sendable, Equatable {
  public static let stateType = "app.twake.chat.public_page"

  public var isEnabled: Bool?
  public let canChange: Bool
  public let link: URL?
  public let isKnownNotPublic: Bool

  public init(isEnabled: Bool?, canChange: Bool, link: URL?, isKnownNotPublic: Bool = false) {
    self.isKnownNotPublic = isKnownNotPublic
    self.isEnabled = isEnabled
    self.canChange = canChange
    self.link = link
  }

  public var showsSwitch: Bool {
    guard canChange, let isEnabled else { return false }
    return isEnabled || link != nil
  }

  public var sharedLink: URL? { isEnabled == true ? link : nil }

  public var isShown: Bool { showsSwitch || sharedLink != nil }

  public static func canChange(canInvite: Bool, powerLevel: Int64, maySend: Bool) -> Bool {
    ChannelSettings.isOwner(canInvite: canInvite, powerLevel: powerLevel) && maySend
  }

  public static func isEnabled(status: Int?, content: [String: Any]?) -> Bool? {
    if status == 404, content?["errcode"] as? String == "M_NOT_FOUND" { return false }
    guard status == 200, let content else { return nil }
    return ChannelSettings.isEnabled(content) == true
  }

  public static func isOffered(
    isDirect: Bool, isSpace: Bool, isUnencrypted: Bool?, joinRule: RoomDetails.JoinRule?,
    historyVisibility: RoomDetails.HistoryVisibility?
  ) -> Bool? {
    guard !isDirect, !isSpace, joinRule == .public, historyVisibility == .worldReadable else {
      return false
    }
    return isUnencrypted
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
