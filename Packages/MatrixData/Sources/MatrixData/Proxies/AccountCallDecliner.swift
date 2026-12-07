import AppShared
import Domain
import Foundation

public actor AccountCallDecliner: CallDeclining {
  public struct SessionLocation: Sendable {
    public let storeDirectory: URL
    public let sessionStore: KeychainSessionStore

    public init(storeDirectory: URL, sessionStore: KeychainSessionStore) {
      self.storeDirectory = storeDirectory
      self.sessionStore = sessionStore
    }
  }

  private let locate: @Sendable (String) -> SessionLocation?

  public init(locate: @escaping @Sendable (String) -> SessionLocation?) {
    self.locate = locate
  }

  public func decline(roomId: String, eventId: String, accountSlot: String) async {
    guard let location = locate(accountSlot) else { return }
    let authentication = MatrixAuthenticationRepository(
      storeDirectory: location.storeDirectory, sessionStore: location.sessionStore,
      lockHolderName: "decline")
    guard (try? await authentication.restoreSession()) != nil else { return }
    let calls = ElementCallProxy(
      authentication: authentication, fallbackURL: nil, clientId: "decline")
    await calls.decline(roomId: roomId, notificationEventId: eventId)
    await authentication.pauseSync()
  }
}
