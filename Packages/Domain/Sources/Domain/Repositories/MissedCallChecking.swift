import Foundation

public protocol MissedCallChecking: Sendable {
  func missedRingStart(roomId: String, eventId: String, accountSlot: String) async -> Date?
}
