import Foundation

public enum NotificationRemoval: Sendable, Equatable {
  case event(String)
  case room(String)
  case account(String)
}

public struct ShownNotification: Sendable, Equatable {
  public let identifier: String
  public let roomId: String?
  public let eventId: String?
  public let userId: String?

  public init(identifier: String, roomId: String?, eventId: String?, userId: String?) {
    self.identifier = identifier
    self.roomId = roomId
    self.eventId = eventId
    self.userId = userId
  }

  public init(identifier: String, threadIdentifier: String, userInfo: [AnyHashable: Any]) {
    let thread = threadIdentifier.isEmpty ? nil : threadIdentifier
    self.init(
      identifier: identifier, roomId: PushPayload.roomId(in: userInfo) ?? thread,
      eventId: PushPayload.eventId(in: userInfo), userId: PushPayload.userId(in: userInfo))
  }
}

public protocol DeliveredNotifications: Sendable {
  func delivered() async -> [ShownNotification]
  func remove(identifiers: [String]) async
}

public enum NotificationCleanup {
  public static func identifiers(
    removing removal: NotificationRemoval, from delivered: [ShownNotification]
  ) -> [String] {
    delivered.compactMap { matches($0, removal) ? $0.identifier : nil }
  }

  public static func apply(_ removal: NotificationRemoval, to center: any DeliveredNotifications)
    async
  {
    let ids = identifiers(removing: removal, from: await center.delivered())
    if !ids.isEmpty { await center.remove(identifiers: ids) }
  }

  public static func removalWhenReadElsewhere(
    eventId: String?, roomId: String?, userId: String?, unreadCount: Int?
  ) -> NotificationRemoval? {
    guard eventId == nil, unreadCount == 0 else { return nil }
    if let roomId, !roomId.isEmpty { return .room(roomId) }
    if let userId, !userId.isEmpty { return .account(userId) }
    return nil
  }

  private static func matches(_ note: ShownNotification, _ removal: NotificationRemoval) -> Bool {
    switch removal {
    case .event(let eventId):
      !eventId.isEmpty && (note.eventId == eventId || note.identifier == eventId)
    case .room(let roomId):
      !roomId.isEmpty && note.roomId == roomId
    case .account(let userId):
      !userId.isEmpty && note.userId == userId
    }
  }
}
