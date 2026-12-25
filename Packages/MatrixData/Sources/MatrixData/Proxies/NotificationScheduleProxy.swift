import Domain
import Foundation
import MatrixRustSDK

public actor NotificationScheduleProxy: NotificationScheduleRepository {
  private let userId: @Sendable () async -> String?
  private let access: any AccountDataAccess
  private var account: (userId: String, document: AccountDataDocument)?
  private var unechoed: (saved: String, before: String?)?

  public init(authentication: MatrixAuthenticationRepository) {
    userId = { await authentication.clientProxy.flatMap { try? $0.userId } }
    access = SDKAccountDataAccess(client: { await authentication.clientProxy?.client })
  }

  init(userId: @escaping @Sendable () async -> String?, access: any AccountDataAccess) {
    self.userId = userId
    self.access = access
  }

  public func schedule(for userId: String) async -> NotificationSchedule? {
    guard await self.userId() == userId else { return nil }
    _ = document(for: userId)
    let stored = await access.storedAccountData(eventType: NotificationSchedule.accountDataType)
    var content = stored
    if let unechoed {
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
    guard await self.userId() == userId else { throw .notSignedIn }
    let document = document(for: userId)
    let before = await access.storedAccountData(eventType: NotificationSchedule.accountDataType)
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
    unechoed = written.value.map { ($0, before) }
  }

  private func document(for userId: String) -> AccountDataDocument {
    if let account, account.userId == userId { return account.document }
    let document = AccountDataDocument(
      eventType: NotificationSchedule.accountDataType, access: access)
    account = (userId, document)
    unechoed = nil
    return document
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
