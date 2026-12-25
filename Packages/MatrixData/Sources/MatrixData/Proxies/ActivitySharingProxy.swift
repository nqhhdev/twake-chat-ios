import Domain
import MatrixRustSDK

public actor ActivitySharingProxy: ActivitySharingRepository {
  private let authentication: MatrixAuthenticationRepository

  public init(authentication: MatrixAuthenticationRepository) {
    self.authentication = authentication
  }

  public func sharesActivity() async -> Bool? {
    await authentication.activitySharing.shares()
  }

  public func setSharesActivity(_ shares: Bool) async throws(SettingsError) {
    guard let client = await authentication.clientProxy?.client else { throw .notSignedIn }
    do {
      try await authentication.activitySharing.set(shares)
    } catch {
      DebugLog.failure("setSharesActivity", error)
      throw .requestFailed
    }
    guard !shares else { return }
    for room in client.rooms() {
      try? await room.typingNotice(isTyping: false)
    }
  }
}
