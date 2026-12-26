public enum NotificationScheduleError: Error, Sendable, Equatable {
  case notSignedIn
  case requestFailed
}

public protocol NotificationScheduleRepository: Sendable {
  func schedule(for userId: String) async -> NotificationSchedule?
  func readSchedule(for userId: String)
    async throws(NotificationScheduleError) -> NotificationSchedule?
  func save(_ schedule: NotificationSchedule, for userId: String)
    async throws(NotificationScheduleError)
}

extension NotificationScheduleRepository {
  public func readSchedule(for userId: String)
    async throws(NotificationScheduleError) -> NotificationSchedule?
  {
    await schedule(for: userId)
  }
}
