public protocol MissedCallChecking: Sendable {
  func isMissed(roomId: String, eventId: String, accountSlot: String) async -> Bool
}
