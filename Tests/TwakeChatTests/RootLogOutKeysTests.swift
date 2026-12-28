import AuthenticationTestSupport
import Domain
import Foundation
import Testing

@testable import Authentication
@testable import TwakeChat

@MainActor
struct RootLogOutKeysTests {
  private let homeserver = URL(string: "https://matrix.example.org")!
  private let session = UserSession(
    userId: "@alice:example.org", deviceId: "DEVICE",
    homeserverURL: URL(string: "https://matrix.example.org")!, accessToken: "token",
    refreshToken: nil)

  private func signedIn(
    savesKeys: Bool, push: (any PushRepository)? = nil
  ) async throws -> (RootCoordinator, FakeAuthenticationRepository, SignedInViewModel) {
    let repository = FakeAuthenticationRepository()
    repository.savedSession = session
    repository.restoreResult = .success(session)
    repository.savesKeys = savesKeys
    let root = RootCoordinator(
      repository: repository, push: push, defaultHomeserver: homeserver)
    await root.start()
    guard case .signedIn(let screen) = root.authentication?.screen else {
      throw AuthenticationError.unknown
    }
    return (root, repository, screen)
  }

  @Test func unsavedKeysAskAndLogNothingOut() async throws {
    let (root, repository, screen) = try await signedIn(savesKeys: false)
    let settings = root.settings(for: screen)

    await settings.logOut()

    #expect(settings.asksToLogOutWithoutKeys)
    #expect(!settings.isLoggingOut)
    #expect(repository.logoutCallCount == 0)
    #expect(repository.savedSession == session)
  }

  @Test func logOutAnywayLogsOutWithoutASecondUpload() async throws {
    let (root, repository, screen) = try await signedIn(savesKeys: false)
    let settings = root.settings(for: screen)
    await settings.logOut()

    await settings.logOutWithoutKeys()

    #expect(repository.saveKeysCallCount == 1)
    #expect(repository.logoutWithoutSavingKeysCallCount == 1)
    #expect(repository.savedSession == nil)
  }

  @Test func savedKeysLogOutWithoutAQuestion() async throws {
    let (root, repository, screen) = try await signedIn(savesKeys: true)
    let settings = root.settings(for: screen)

    await settings.logOut()

    #expect(!settings.asksToLogOutWithoutKeys)
    #expect(repository.saveKeysCallCount == 2)
    #expect(repository.logoutCallCount == 1)
    #expect(repository.logoutWithoutSavingKeysCallCount == 0)
  }

  @Test func aKeyThatCannotBeSavedAfterTheFirstUploadStillAsks() async throws {
    let (root, repository, screen) = try await signedIn(savesKeys: true)
    repository.laterSavesKeys = false
    let settings = root.settings(for: screen)

    await settings.logOut()

    #expect(settings.asksToLogOutWithoutKeys)
    #expect(repository.saveKeysCallCount == 2)
    #expect(repository.logoutCallCount == 0)
    #expect(repository.savedSession == session)
  }

  @Test func cancellingAfterKeysWereNotSavedLeavesPushRegistered() async throws {
    let push = PushCenterTests.RecordingPush()
    let (root, repository, screen) = try await signedIn(savesKeys: true, push: push)
    repository.laterSavesKeys = false
    await root.push.didReceive(deviceToken: Data([1, 2, 3]))
    let settings = root.settings(for: screen)

    await settings.logOut()
    settings.asksToLogOutWithoutKeys = false

    #expect(await push.unregisterCount == 1)
    #expect(await push.registered.map(\.0) == [Data([1, 2, 3]), Data([1, 2, 3])])
    #expect(repository.savedSession == session)
  }

  @Test func aSessionTheServerEndedAsksNothing() async throws {
    let (root, repository, _) = try await signedIn(savesKeys: false)

    await root.sessionExpired()

    #expect(repository.saveKeysCallCount == 0)
    #expect(repository.logoutCallCount == 1)
  }

  @Test func aDeletedAccountAsksNothing() async throws {
    let (root, repository, _) = try await signedIn(savesKeys: false)

    await root.accountDeleted()

    #expect(repository.saveKeysCallCount == 0)
    #expect(repository.logoutCallCount == 1)
  }

  @Test func logOutAfterAFailedRestoreAsksBeforeTheStoreIsRemoved() async {
    let repository = FakeAuthenticationRepository()
    repository.savedSession = session
    repository.restoreResult = .failure(.unknown)
    repository.savesKeys = false
    let root = RootCoordinator(repository: repository, defaultHomeserver: homeserver)
    await root.start()

    await root.logOutAfterFailedRestore()

    #expect(root.asksToLogOutWithoutKeys)
    #expect(root.state == .restoreFailed)
    #expect(repository.logoutCallCount == 0)

    await root.logOutAfterFailedRestore(savingKeys: false)

    #expect(repository.logoutWithoutSavingKeysCallCount == 1)
    #expect(root.state == .restored(nil))
  }
}
