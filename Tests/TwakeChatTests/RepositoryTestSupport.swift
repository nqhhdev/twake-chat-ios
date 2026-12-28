import AppShared
import Domain
import Foundation

@testable import MatrixData

enum TestLimits {
  static let slowRunner = Duration.seconds(120)
}

extension MatrixAuthenticationRepository {
  static func forTests(
    storeDirectory: URL, sessionStore: KeychainSessionStore, lockHolderName: String = "tests",
    signsOutWithoutStore: Bool = false,
    onSessionChange: @escaping @Sendable (SessionChange) -> Void = { _ in },
    temporaryFiles: TemporaryFiles = TemporaryFiles(),
    outgoingDirectory: URL = OutgoingFiles.directory(for: "default"),
    retireLimit: Duration = TestLimits.slowRunner, preferences: sending UserDefaults = .standard,
    listedUserId: @escaping @Sendable () -> String? = { nil },
    retireClock: any Clock<Duration> = ContinuousClock(),
    logoutAnswerLimit: Duration = TestLimits.slowRunner,
    serverLogoutLimit: Duration = TestLimits.slowRunner,
    requestTimeout: Duration = TestLimits.slowRunner,
    syncStopLimit: Duration = TestLimits.slowRunner,
    roomSnapshotLimit: Duration = TestLimits.slowRunner,
    removeStore: @escaping @Sendable (URL) throws -> Void = {
      try FileManager.default.removeItem(at: $0)
    },
    serverVersions: @escaping @Sendable (URL) async -> Data? = { _ in nil },
    restoreClient: (@Sendable (StoredSession) async throws -> ClientProxy)? = nil
  ) -> MatrixAuthenticationRepository {
    MatrixAuthenticationRepository(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: lockHolderName,
      signsOutWithoutStore: signsOutWithoutStore, onSessionChange: onSessionChange,
      temporaryFiles: temporaryFiles, outgoingDirectory: outgoingDirectory,
      retireLimit: retireLimit, preferences: preferences, listedUserId: listedUserId,
      retireClock: retireClock, logoutAnswerLimit: logoutAnswerLimit,
      serverLogoutLimit: serverLogoutLimit, requestTimeout: requestTimeout,
      syncStopLimit: syncStopLimit, roomSnapshotLimit: roomSnapshotLimit,
      removeStore: removeStore,
      serverVersions: serverVersions, restoreClient: restoreClient)
  }

  static func forTests(
    storeDirectory: URL, sessionStore: KeychainSessionStore, lockHolderName: String = "tests",
    preferences: sending UserDefaults = .standard,
    applyMediaPolicy: @escaping MediaPolicyApplier,
    serverVersions: @escaping @Sendable (URL) async -> Data? = { _ in nil },
    restoreClient: (@Sendable (StoredSession) async throws -> ClientProxy)? = nil
  ) -> MatrixAuthenticationRepository {
    MatrixAuthenticationRepository(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: lockHolderName,
      retireLimit: TestLimits.slowRunner, preferences: preferences,
      applyMediaPolicy: applyMediaPolicy, logoutAnswerLimit: TestLimits.slowRunner,
      serverLogoutLimit: TestLimits.slowRunner, requestTimeout: TestLimits.slowRunner,
      syncStopLimit: TestLimits.slowRunner, roomSnapshotLimit: TestLimits.slowRunner,
      serverVersions: serverVersions,
      restoreClient: restoreClient)
  }
}
