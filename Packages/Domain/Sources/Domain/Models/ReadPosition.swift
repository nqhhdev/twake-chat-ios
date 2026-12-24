import Foundation

public struct ReadPosition: Equatable, Sendable {
  public let eventId: String
  public let readAt: Date?
  public let isOffline: Bool

  public init(eventId: String, readAt: Date? = nil, isOffline: Bool = false) {
    self.eventId = eventId
    self.readAt = readAt
    self.isOffline = isOffline
  }
}
