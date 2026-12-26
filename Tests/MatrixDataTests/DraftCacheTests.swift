import Testing

@testable import MatrixData

struct DraftCacheTests {
  private let room = "!a:example.org"

  private actor Store {
    private(set) var reads = 0
    var draft: String?

    init(_ draft: String? = nil) {
      self.draft = draft
    }

    func read() -> String? {
      reads += 1
      return draft
    }
  }

  private struct Unreadable: Error {}

  @Test func twoHundredRoomsAreReadOnceHoweverOftenTheyAreUpdated() async {
    let cache = DraftCache()
    let store = Store()

    for _ in 0..<3 {
      for index in 0..<200 {
        _ = await cache.draft(in: "!\(index)") { await store.read() }
      }
    }

    #expect(await store.reads == 200)
  }

  @Test func aSavedDraftIsShownWithoutReadingTheStore() async {
    let cache = DraftCache()
    let store = Store("old")

    cache.store("new", in: room)

    #expect(await cache.draft(in: room) { await store.read() } == "new")
    #expect(await store.reads == 0)
  }

  @Test func aDraftSavedWhileTheStoreIsReadIsNotOverwritten() async {
    let cache = DraftCache()

    let found = await cache.draft(in: room) {
      cache.store("new", in: room)
      return "old"
    }

    #expect(found == "new")
    #expect(await cache.draft(in: room) { "old" } == "new")
  }

  @Test func aDraftClearedWhileTheStoreIsReadStaysCleared() async {
    let cache = DraftCache()

    let found = await cache.draft(in: room) {
      cache.store(nil, in: room)
      return "old"
    }

    #expect(found == nil)
    #expect(await cache.draft(in: room) { "old" } == nil)
  }

  @Test func aFailedReadOrAForgottenDraftIsReadAgain() async {
    let cache = DraftCache()

    #expect(await cache.draft(in: room) { throw Unreadable() } == nil)
    #expect(await cache.draft(in: room) { "kept" } == "kept")
    cache.forget(room)
    #expect(await cache.draft(in: room) { "stored" } == "stored")
  }
}
