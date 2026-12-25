public enum NotificationScheduleError: Error, Sendable, Equatable {
  case notSignedIn
  case requestFailed
}

public protocol NotificationScheduleRepository: Sendable {
  func schedule(for userId: String) async -> NotificationSchedule?
  func save(_ schedule: NotificationSchedule, for userId: String)
    async throws(NotificationScheduleError)
}
