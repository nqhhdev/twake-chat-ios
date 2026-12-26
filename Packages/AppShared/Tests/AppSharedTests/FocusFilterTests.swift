import Foundation
import Testing

@testable import AppShared

struct FocusFilterTests {
  private let accounts = AccountList(accounts: [
    AccountRecord(userId: "@work:example.org", slot: .legacy),
    AccountRecord(userId: "@home:example.org", slot: AccountSlot(id: "two")),
  ])

  private func silences(
    _ userId: String?, showing: [String]?, stored: Data? = nil, isRing: Bool = false
  ) -> Bool {
    FocusFilter.silences(
      userId: userId, isRing: isRing,
      stored: showing.map { try! JSONEncoder().encode(FocusFilter(accounts: $0)) } ?? stored,
      accounts: accounts)
  }

  @Test func onlyTheAccountsLeftOutAreSilenced() {
    #expect(silences("@home:example.org", showing: ["@work:example.org"]))
    #expect(!silences("@work:example.org", showing: ["@work:example.org"]))
  }

  @Test func aRingIsNeverSilenced() {
    #expect(!silences("@home:example.org", showing: ["@work:example.org"], isRing: true))
  }

  @Test func everythingShowsWithoutAUsableFilter() {
    #expect(!silences("@home:example.org", showing: nil))
    #expect(!silences("@home:example.org", showing: []))
    #expect(!silences("@home:example.org", showing: nil, stored: Data("{".utf8)))
    #expect(!silences("@home:example.org", showing: ["@removed:example.org"]))
    #expect(
      !silences("@home:example.org", showing: ["@work:example.org", "@removed:example.org"]))
    #expect(!silences(nil, showing: ["@work:example.org"]))
    #expect(!silences("@unknown:example.org", showing: ["@work:example.org"]))
  }

  @Test func theStoreKeepsTheChoiceAndForgetsAnEmptyOne() throws {
    let suite = "focus-filter-284-\(UUID().uuidString)"
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    let store = FocusFilterStore(suiteName: suite)

    store.record(FocusFilter(accounts: ["@work:example.org"]))
    let data = try #require(store.data())
    #expect(
      try JSONDecoder().decode(FocusFilter.self, from: data)
        == FocusFilter(accounts: ["@work:example.org"]))

    store.record(FocusFilter(accounts: []))
    #expect(store.data() == nil)
  }
}
