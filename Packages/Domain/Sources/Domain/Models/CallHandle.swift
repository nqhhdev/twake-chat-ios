import Foundation

public struct CallHandle: Sendable, Equatable {
  public let userId: String
  public let roomId: String

  private static let scheme = "twake:"
  private static let maximumLength = 255

  public init?(userId: String, roomId: String) {
    guard Self.isUserId(userId), Self.isRoomId(roomId) else { return nil }
    self.userId = userId
    self.roomId = roomId
  }

  public init?(_ value: String) {
    guard value.hasPrefix(Self.scheme) else { return nil }
    let parts = value.dropFirst(Self.scheme.count)
      .split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 2 else { return nil }
    self.init(userId: Self.decoded(parts[0]), roomId: Self.decoded(parts[1]))
    guard Array(self.value.utf8) == Array(value.utf8) else { return nil }
  }

  public var value: String {
    "\(Self.scheme)\(Self.encoded(userId))/\(Self.encoded(roomId))"
  }

  private static func encoded(_ part: String) -> String {
    part.replacingOccurrences(of: "%", with: "%25").replacingOccurrences(of: "/", with: "%2F")
  }

  private static func decoded(_ part: Substring) -> String {
    part.replacingOccurrences(of: "%2F", with: "/").replacingOccurrences(of: "%25", with: "%")
  }

  private static func isUserId(_ id: String) -> Bool {
    guard isIdentifier(id, sigil: "@"), let colon = id.firstIndex(of: ":") else { return false }
    return id.index(after: id.startIndex) < colon && id.index(after: colon) < id.endIndex
  }

  private static func isRoomId(_ id: String) -> Bool {
    isIdentifier(id, sigil: "!")
  }

  private static func isIdentifier(_ id: String, sigil: Character) -> Bool {
    let forbidden = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
    return id.first == sigil && id.utf8.count > 1 && id.utf8.count <= maximumLength
      && !id.unicodeScalars.contains(where: forbidden.contains)
  }
}
