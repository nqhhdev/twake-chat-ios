import AppShared
import Domain
import DomainTestSupport
import Foundation
import Testing

@testable import MatrixData

private final class WeakProxy {
  weak var value: ClientProxy?

  init(_ value: ClientProxy?) {
    self.value = value
  }
}

@Suite(.serialized)
struct RetiredClientTests {
  private let sessionStore: KeychainSessionStore
  private let storeDirectory: URL

  init() throws {
    let group = try #require(
      Bundle.main.object(forInfoDictionaryKey: "KeychainAccessGroup") as? String)
    sessionStore = KeychainSessionStore(
      service: "app.twake.ios.chat.tests.retired-client", accessGroup: group,
      items: InMemoryKeychainItems())
    try sessionStore.delete()
    storeDirectory = FileManager.default.temporaryDirectory
      .appending(path: "RetiredClientTests-\(UUID().uuidString)", directoryHint: .isDirectory)
  }

  private func cleanUp() {
    try? sessionStore.delete()
    try? FileManager.default.removeItem(at: storeDirectory)
  }

  @Test
  func closingTheRepositoryFreesItsSyncingClientForGood() async throws {
    defer { cleanUp() }
    let server = try FakeHomeserver(responses: [
      "/sync": (status: "200 OK", body: #"{"pos":"1","lists":{},"rooms":{},"extensions":{}}"#)
    ])
    defer { server.stop() }
    try sessionStore.save(
      StoredSession(
        userId: "@alice:example.org", deviceId: "DEVICE", homeserverURL: server.url,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native"))
    let repository = MatrixAuthenticationRepository.forTests(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: "tests",
      retireLimit: .seconds(3600))
    _ = try #require(try await repository.restoreSession())
    let client = WeakProxy(await repository.clientProxy)
    #expect(client.value != nil)
    _ = try await client.value?.startSync()
    await server.waitUntil { requests in requests.contains { $0.contains("/sync") } }

    await repository.close()

    await waitUntil(within: .seconds(30)) { client.value == nil }
    #expect(await repository.clientProxy == nil)
    let expirationsEnded = await waitForValue { () -> Bool in
      for await _ in await repository.sessionExpirations() {}
      return true
    }
    #expect(expirationsEnded == true)
    await #expect(throws: AuthenticationError.self) {
      _ = try await repository.restoreSession()
    }
  }
}
