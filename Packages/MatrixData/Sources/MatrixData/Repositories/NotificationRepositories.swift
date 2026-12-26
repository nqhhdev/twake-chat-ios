import os

public final class NotificationRepositories: Sendable {
  private let repositories = OSAllocatedUnfairLock<[String: MatrixAuthenticationRepository]>(
    initialState: [:])

  public init() {}

  public func repository(
    for slot: String, make: @Sendable () -> MatrixAuthenticationRepository
  ) -> MatrixAuthenticationRepository {
    repositories.withLock { stored in
      if let existing = stored[slot] { return existing }
      let created = make()
      stored[slot] = created
      return created
    }
  }
}
