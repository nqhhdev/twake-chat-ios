import Foundation

public struct NotificationContent: Sendable, Equatable {
  public let title: String
  public let subtitle: String
  public let body: String
  public let senderId: String
  public let senderName: String
  public let roomName: String
  public let isDirect: Bool
  public let threadId: String?
  public let isMessage: Bool
  public var senderAvatar: Data?
  public var roomAvatar: Data?
  public let ring: CallRing?

  public init(
    title: String, subtitle: String, body: String, senderId: String = "", senderName: String = "",
    roomName: String = "", isDirect: Bool = false, threadId: String? = nil, isMessage: Bool = false,
    senderAvatar: Data? = nil, roomAvatar: Data? = nil, ring: CallRing? = nil
  ) {
    self.title = title
    self.subtitle = subtitle
    self.body = body
    self.senderId = senderId
    self.senderName = senderName
    self.roomName = roomName
    self.isDirect = isDirect
    self.threadId = threadId
    self.isMessage = isMessage
    self.senderAvatar = senderAvatar
    self.roomAvatar = roomAvatar
    self.ring = ring
  }
}

public enum NotificationClearance: Sendable, Equatable {
  case none
  case event(String)
  case pushedEvent
  case room

  public static func parsed(from rawEvent: String) -> NotificationClearance {
    guard
      let event = try? JSONSerialization.jsonObject(with: Data(rawEvent.utf8)) as? [String: Any],
      let type = event["type"] as? String
    else { return .none }
    switch type {
    case "m.receipt":
      return .room
    case "m.room.redaction":
      if let id = nonEmpty(event["redacts"]) { return .event(id) }
      if let content = event["content"] as? [String: Any], let id = nonEmpty(content["redacts"]) {
        return .event(id)
      }
      return .pushedEvent
    default:
      return .none
    }
  }

  private static func nonEmpty(_ value: Any?) -> String? {
    guard let text = value as? String, !text.isEmpty else { return nil }
    return text
  }
}

public enum NotificationOutcome: Sendable, Equatable {
  case show(NotificationContent)
  case hide(NotificationClearance)
  case generic
}

public protocol NotificationContentRepository: Sendable {
  func content(roomId: String, eventId: String) async -> NotificationOutcome
  func picture(appLockIsOn: Bool?) async -> URLRequest?
}
