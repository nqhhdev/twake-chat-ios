import Foundation

public struct ReadPosition: Equatable, Sendable {
  public let eventId: String
  public let readAt: Date?
  public let isOffline: Bool
  public let isAllRead: Bool

  public init(
    eventId: String, readAt: Date? = nil, isOffline: Bool = false, isAllRead: Bool = false
  ) {
    self.isAllRead = isAllRead
    self.eventId = eventId
    self.readAt = readAt
    self.isOffline = isOffline
  }
}
