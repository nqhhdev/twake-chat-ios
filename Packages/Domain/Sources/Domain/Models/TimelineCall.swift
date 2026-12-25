import Foundation

public struct TimelineCall: Sendable, Equatable {
  public enum Media: Sendable, Equatable {
    case voice
    case video

    public init?(intent: String?) {
      switch intent {
      case "audio": self = .voice
      case "video": self = .video
      default: return nil
      }
    }
  }

  public let senderName: String
  public let isOwn: Bool
  public let date: Date
  public let media: Media?
  public let hasMembers: Bool
  public let isDeclinedByOwnUser: Bool
  public let isDeclinedByOthers: Bool

  public init(
    senderName: String, isOwn: Bool, date: Date, media: Media? = nil, hasMembers: Bool = false,
    isDeclinedByOwnUser: Bool = false, isDeclinedByOthers: Bool = false
  ) {
    self.senderName = senderName
    self.isOwn = isOwn
    self.date = date
    self.media = media
    self.hasMembers = hasMembers
    self.isDeclinedByOwnUser = isDeclinedByOwnUser
    self.isDeclinedByOthers = isDeclinedByOthers
  }
}
