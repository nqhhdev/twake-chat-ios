import Foundation

public struct ChannelSettings: Sendable, Equatable {
  public static let gifsStateType = "app.twake.chat.gifs"

  public let isOwner: Bool
  public var gifsEnabled: Bool
  public var publicPage: PublicPage?

  public init(isOwner: Bool, gifsEnabled: Bool, publicPage: PublicPage? = nil) {
    self.isOwner = isOwner
    self.gifsEnabled = gifsEnabled
    self.publicPage = publicPage
  }

  public static func isOwner(canInvite: Bool, powerLevel: Int64) -> Bool {
    canInvite && powerLevel >= 100
  }

  public static func isEnabled(_ content: [String: Any]?) -> Bool? {
    content?["enabled"] as? Bool
  }
}
