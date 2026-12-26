import Domain
import Foundation
import MatrixRustSDK

public actor NotificationScheduleProxy: NotificationScheduleRepository {
  struct Session: Sendable {
    let userId: String
    let access: any AccountDataAccess
  }

  private let session: @Sendable () async -> Session?
  private var unechoed: (userId: String, saved: String, before: String?)?

  public init(authentication: MatrixAuthenticationRepository) {
    session = {
      guard let proxy = await authentication.clientProxy, let userId = try? proxy.userId
      else { return nil }
      let client = proxy.client
      return Session(userId: userId, access: SDKAccountDataAccess(client: { client }))
    }
  }

  init(session: @escaping @Sendable () async -> Session?) {
    self.session = session
  }

  public func schedule(for userId: String) async -> NotificationSchedule? {
    try? await readSchedule(for: userId)
  }

  public func readSchedule(for userId: String)
    async throws(NotificationScheduleError) -> NotificationSchedule?
  {
    guard let session = await session(), session.userId == userId else { throw .notSignedIn }
    let stored: String?
    do {
      stored = try await session.access.readStoredAccountData(
        eventType: NotificationSchedule.accountDataType)
    } catch {
      throw .requestFailed
    }
    var content = stored
    if let unechoed, unechoed.userId == userId {
      if stored == unechoed.before {
        content = unechoed.saved
      } else {
        self.unechoed = nil
      }
    }
    return content.flatMap { NotificationSchedule(json: Data($0.utf8)) }
  }

  public func save(_ schedule: NotificationSchedule, for userId: String)
    async throws(NotificationScheduleError)
  {
    guard let session = await session(), session.userId == userId else { throw .notSignedIn }
    let document = AccountDataDocument(
      eventType: NotificationSchedule.accountDataType, access: session.access)
    let before = await session.access.storedAccountData(
      eventType: NotificationSchedule.accountDataType)
    let written = Written()
    do {
      try await document.update { snapshot in
        let data = schedule.json(keeping: snapshot.fresh.map { Data($0.utf8) })
        let content = data.flatMap { String(data: $0, encoding: .utf8) }
        written.set(content)
        return content
      }
    } catch {
      DebugLog.failure("saveNotificationSchedule", error)
      throw .requestFailed
    }
    unechoed = written.value.map { (userId, $0, before) }
  }
}

private final class Written: @unchecked Sendable {
  private let lock = NSLock()
  private var content: String?

  var value: String? { lock.withLock { content } }

  func set(_ content: String?) {
    lock.withLock { self.content = content }
  }
}
