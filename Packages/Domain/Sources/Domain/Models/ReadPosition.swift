import Foundation

public struct ReadPosition: Equatable, Sendable {
  public let eventId: String
  public let readAt: Date?

  public init(eventId: String, readAt: Date? = nil) {
    self.eventId = eventId
    self.readAt = readAt
  }
}
