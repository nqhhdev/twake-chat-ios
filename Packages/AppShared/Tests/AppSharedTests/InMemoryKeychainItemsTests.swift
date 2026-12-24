import AppShared
import Foundation
import Security
import Testing

struct InMemoryKeychainItemsTests {
  private let items = InMemoryKeychainItems()

  private func store(account: String = "session") -> KeychainSessionStore {
    KeychainSessionStore(service: "service", accessGroup: "group", account: account, items: items)
  }

  private func session(accessToken: String, deviceId: String = "DEVICE") -> StoredSession {
    StoredSession(
      userId: "@alice:example.org", deviceId: deviceId,
      homeserverURL: URL(string: "https://matrix.example.org")!,
      accessToken: accessToken, refreshToken: "refresh")
  }

  @Test func aSavedSessionIsReadOverwrittenAndDeleted() throws {
    #expect(try store().load() == nil)
    try store().save(session(accessToken: "token-1"))
    try store().save(session(accessToken: "token-2"))
    #expect(try store().load() == session(accessToken: "token-2"))
    try store().delete()
    try store().delete()
    #expect(try store().load() == nil)
  }

  @Test func eachAccountHasItsOwnItem() throws {
    try store().save(session(accessToken: "token-1"))
    #expect(try store(account: "other").load() == nil)
    try store(account: "other").delete()
    #expect(try store().load() == session(accessToken: "token-1"))
  }

  @Test func refreshedTokensOnlyUpdateTheSavedDevice() throws {
    #expect(try !store().saveRefreshedTokens(session(accessToken: "token-1")))
    try store().save(session(accessToken: "token-1"))
    #expect(try !store().saveRefreshedTokens(session(accessToken: "token-2", deviceId: "OTHER")))
    #expect(try store().load() == session(accessToken: "token-1"))
    #expect(try store().saveRefreshedTokens(session(accessToken: "token-3")))
    #expect(try store().load() == session(accessToken: "token-3"))
  }

  @Test func aFailingKeychainMakesEveryCallThrow() {
    let failing = KeychainSessionStore(
      service: "service", accessGroup: "group",
      items: InMemoryKeychainItems(failing: errSecMissingEntitlement))
    let refused = KeychainSessionStoreError(status: errSecMissingEntitlement)
    #expect(throws: refused) { try failing.load() }
    #expect(throws: refused) { try failing.save(session(accessToken: "token-1")) }
    #expect(throws: refused) { try failing.delete() }
  }
}
