import AppShared
import Domain
import Foundation
import Security
import Testing

@testable import MatrixData

private func message(_ id: String, body: TimelineMessage.Body = .text("hi")) -> TimelineMessage {
  TimelineMessage(
    eventId: id, senderId: "@b:example.org", senderName: "Bob", isOwn: false,
    date: Date(timeIntervalSince1970: 0), body: body)
}

private func shown(_ state: PinnedState) -> [String] {
  state.messages.compactMap(\.eventId)
}

struct PinnedStateTests {
  @Test func allPinsLoadFourAtATimeAndShowInPinOrder() {
    var state = PinnedState()
    let ids = (0..<200).map { "$\($0)" }
    state.apply(.pins(ids))
    var order: [String] = []
    var batch = state.startLoading(upTo: 4)
    while !batch.isEmpty {
      #expect(batch.count <= 4)
      for id in batch.reversed() { state.apply(.loaded(id, .found(message(id)))) }
      order += batch
      batch = state.startLoading(upTo: 4)
    }
    #expect(order == ids)
    #expect(shown(state) == ids)
  }

  @Test func aPinThatIsGoneIsNotAskedForAgain() {
    var state = PinnedState()
    state.apply(.pins(["$a", "$b"]))
    #expect(state.startLoading(upTo: 4) == ["$a", "$b"])
    state.apply(.loaded("$a", .gone))
    state.apply(.loaded("$b", .found(message("$b"))))
    state.apply(.pins(["$a", "$b", "$c"]))
    state.apply(.reconnected)
    #expect(state.startLoading(upTo: 4) == ["$c"])
    #expect(shown(state) == ["$b"])
  }

  @Test func aNetworkFailureIsTriedAgainWhenThePinsChangeOrTheConnectionReturns() {
    var state = PinnedState()
    state.apply(.pins(["$a"]))
    _ = state.startLoading(upTo: 4)
    state.apply(.loaded("$a", .failed))
    #expect(state.startLoading(upTo: 4).isEmpty)
    state.apply(.reconnected)
    #expect(state.startLoading(upTo: 4) == ["$a"])
    state.apply(.loaded("$a", .failed))
    state.apply(.pins(["$a", "$b"]))
    #expect(state.startLoading(upTo: 4) == ["$a", "$b"])
  }

  @Test func anEditShowsAndARedactionRemovesThePin() {
    var state = PinnedState()
    state.apply(.pins(["$a", "$b"]))
    _ = state.startLoading(upTo: 4)
    state.apply(.changed([message("$a", body: .text("edited"))]))
    state.apply(.loaded("$a", .found(message("$a"))))
    state.apply(.loaded("$b", .found(message("$b"))))
    #expect(state.messages.first?.body == .text("edited"))
    state.apply(.changed([message("$a", body: .redacted), message("$other")]))
    #expect(shown(state) == ["$b"])
  }
}

struct PinnedFollowTests {
  @Test func followingStopsWhenTheFeedCloses() async {
    let feed = PinnedFeed()
    let (stream, continuation) = AsyncStream<[TimelineMessage]>.makeStream()
    let following = Task {
      await PinnedEvents.follow(feed, into: continuation) { .found(message($0)) }
    }
    feed.pin(["$a"])
    var updates = stream.makeAsyncIterator()
    #expect(await updates.next()?.compactMap(\.eventId) == ["$a"])

    feed.finish()
    await following.value

    #expect(await updates.next() == nil)
  }

  @Test func closingTheProxyEndsItsStreams() async throws {
    let repository = MatrixAuthenticationRepository(
      storeDirectory: FileManager.default.temporaryDirectory.appending(path: "store-\(UUID())"),
      sessionStore: KeychainSessionStore(
        service: "app.twake.ios.chat.tests.pinned", accessGroup: "tests",
        items: InMemoryKeychainItems(failing: errSecMissingEntitlement)))
    let proxy = TimelineProxy(roomId: "!r:example.org", authentication: repository)
    let (changes, changesContinuation) = AsyncStream<Void>.makeStream()
    await proxy.follow(
      RoomFeed(
        objects: nil, changes: changes, changesContinuation: changesContinuation,
        pinned: PinnedFeed()))
    let pins = await proxy.pinnedUpdates()
    let roomChanges = await proxy.roomChanges()

    await proxy.close()

    for await _ in pins {}
    for await _ in roomChanges {}
    #expect(await proxy.roomFeed == nil)
    #expect(await proxy.pinnedTask == nil)
  }
}
