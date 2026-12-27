import AppShared
import Domain
import Foundation
import MatrixData
import Security
import Testing

struct SignOutOutgoingFilesTests {
  @Test func signOutRemovesTheOutgoingFilesAndRefusesNewOnes() async throws {
    let account = OutgoingFiles.directory(for: "signout-\(UUID().uuidString)")
    let folder = try OutgoingFiles.newFolder(in: account)
    try Data([1]).write(to: folder.appending(path: "picked.jpg"))
    let repository = MatrixAuthenticationRepository.forTests(
      storeDirectory: FileManager.default.temporaryDirectory.appending(path: "store-\(UUID())"),
      sessionStore: KeychainSessionStore(
        service: "app.twake.ios.chat.tests.signout", accessGroup: "tests",
        items: InMemoryKeychainItems(failing: errSecMissingEntitlement)),
      outgoingDirectory: account)

    try? await repository.logout()

    #expect(!FileManager.default.fileExists(atPath: account.path(percentEncoded: false)))
    #expect(throws: OutgoingFiles.Closed.self) { try OutgoingFiles.newFolder(in: account) }
    #expect(!FileManager.default.fileExists(atPath: account.path(percentEncoded: false)))
  }
}
