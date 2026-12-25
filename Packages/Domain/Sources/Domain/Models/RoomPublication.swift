import Foundation

public struct RoomPublication: Sendable, Equatable {
  public enum Listing: Sendable, Equatable {
    case listed
    case unlisted
    case unknown
  }

  public var listing: Listing
  public var address: String?
  public let serverName: String

  public init(listing: Listing, address: String?, serverName: String) {
    self.listing = listing
    self.address = address
    self.serverName = serverName
  }
}

public enum RoomAddress {
  public static let byteLimit = 255

  public static func alias(localPart: String, serverName: String) -> String {
    "#\(localPart):\(serverName)"
  }

  public static func isValid(localPart: String, serverName: String) -> Bool {
    let allowed = "abcdefghijklmnopqrstuvwxyz0123456789._-"
    return !localPart.isEmpty && !serverName.isEmpty && localPart.allSatisfy(allowed.contains)
      && alias(localPart: localPart, serverName: serverName).utf8.count <= byteLimit
  }

  public static func localPart(of alias: String) -> String? {
    guard alias.hasPrefix("#"), let colon = alias.firstIndex(of: ":") else { return nil }
    return String(alias[alias.index(after: alias.startIndex)..<colon])
  }
}
