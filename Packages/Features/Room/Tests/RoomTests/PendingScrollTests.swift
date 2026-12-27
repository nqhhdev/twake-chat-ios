import Testing

@testable import Room

struct PendingScrollTests {
  @Test func aScrollArmedBeforeTheReaderActedIsStale() {
    let pending = PendingScroll(step: .restore(rowId: "a", offset: 3), actions: 2)

    #expect(pending.isCurrent(2))
    #expect(!pending.isCurrent(3))
  }
}
