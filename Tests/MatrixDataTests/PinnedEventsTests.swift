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
  @Test func allPinsLoadInGroupsOfFourNewestFirstAndShowInPinOrder() {
    var state = PinnedState()
    let ids = (0..<200).map { "$\($0)" }
    state.apply(.pins(ids))
    var order: [String] = []
    var group = state.startGroup(of: 4)
    while !group.isEmpty {
      #expect(group.count <= 4)
      #expect(state.startGroup(of: 4).isEmpty)
      for id in group { state.apply(.loaded(id, .found(message(id)))) }
      order += group
      group = state.startGroup(of: 4)
    }
    #expect(order == ids.reversed())
    #expect(shown(state) == ids)
  }

  @Test func whatWasShownStaysWhileItLoadsAgain() {
    var state = PinnedState(previous: [message("$a"), message("$b")])
    state.apply(.pins(["$a", "$b"]))
    #expect(shown(state) == ["$a", "$b"])
    _ = state.startGroup(of: 4)
    state.apply(.loaded("$a", .failed))
    state.apply(.loaded("$b", .gone))
    #expect(shown(state) == ["$a"])
  }

  @Test func aPinThatIsGoneIsNotAskedForAgain() {
    var state = PinnedState()
    state.apply(.pins(["$a", "$b"]))
    #expect(state.startGroup(of: 4) == ["$b", "$a"])
    state.apply(.loaded("$a", .gone))
    state.apply(.loaded("$b", .found(message("$b"))))
    state.apply(.pins(["$a", "$b", "$c"]))
    state.apply(.reconnected)
    #expect(state.startGroup(of: 4) == ["$c"])
    #expect(shown(state) == ["$b"])
  }

  @Test func aNetworkFailureIsTriedAgainWhenThePinsChangeOrTheConnectionReturns() {
    var state = PinnedState()
    state.apply(.pins(["$a"]))
    _ = state.startGroup(of: 4)
    state.apply(.loaded("$a", .failed))
    #expect(state.startGroup(of: 4).isEmpty)
    state.apply(.reconnected)
    #expect(state.startGroup(of: 4) == ["$a"])
    state.apply(.loaded("$a", .failed))
    state.apply(.pins(["$a", "$b"]))
    #expect(state.startGroup(of: 4) == ["$b", "$a"])
  }

  @Test func anEditShowsAndARedactionRemovesThePin() {
    var state = PinnedState()
    state.apply(.pins(["$a", "$b"]))
    _ = state.startGroup(of: 4)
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

  @Test func thePinsArePublishedOncePerGroupNewestFirst() async {
    let feed = PinnedFeed()
    let (stream, continuation) = AsyncStream<[TimelineMessage]>.makeStream()
    let following = Task {
      await PinnedEvents.follow(feed, into: continuation) { .found(message($0)) }
    }
    let ids = (0..<6).map { "$\($0)" }
    feed.pin(ids)
    var updates = stream.makeAsyncIterator()
    #expect(await updates.next()?.compactMap(\.eventId) == Array(ids.suffix(4)))
    #expect(await updates.next()?.compactMap(\.eventId) == ids)
    feed.finish()
    await following.value
  }

  @Test func anEmptyListFromTheServerRemovesAStalePin() async {
    let feed = PinnedFeed()
    let (stream, continuation) = AsyncStream<[TimelineMessage]>.makeStream()
    let following = Task {
      await PinnedEvents.follow(feed, into: continuation) { .found(message($0)) }
    }
    feed.pin(["$a"])
    var updates = stream.makeAsyncIterator()
    #expect(await updates.next()?.compactMap(\.eventId) == ["$a"])

    await feed.refresh { [] }

    #expect(await updates.next() == [])
    feed.finish()
    await following.value
  }

  @Test func anAnswerOlderThanAWriteIsDropped() async {
    let feed = PinnedFeed()
    let (stream, continuation) = AsyncStream<[TimelineMessage]>.makeStream()
    let following = Task {
      await PinnedEvents.follow(feed, into: continuation) { .found(message($0)) }
    }

    await feed.refresh {
      feed.wrote(["$b"])
      return ["$a", "$b"]
    }

    var updates = stream.makeAsyncIterator()
    #expect(await updates.next()?.compactMap(\.eventId) == ["$b"])
    feed.finish()
    #expect(await updates.next() == nil)
    await following.value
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

struct PinnedIdsTests {
  @Test(arguments: [
    (200, #"{"pinned":["$a","$b"]}"#, ["$a", "$b"]),
    (200, #"{"pinned":[]}"#, []),
    (200, "{}", []),
    (404, #"{"errcode":"M_NOT_FOUND"}"#, []),
  ])
  func theServerAnswerIsTheListOfPins(status: Int, body: String, ids: [String]) {
    #expect(PinnedIds.read(status: status, data: Data(body.utf8)) == ids)
  }

  @Test func aFailedAnswerKeepsWhatIsShown() {
    #expect(PinnedIds.read(status: 500, data: Data("{}".utf8)) == nil)
  }

  @Test func oneOfSeveralIsUnpinnedAndTheLastLeavesAnEmptyList() {
    let one = PinnedIds.changing(["$a", "$b"], eventId: "$a", isPinned: false)
    #expect(one == ["$b"])
    #expect(PinnedIds.changing(one, eventId: "$b", isPinned: false) == [])
    #expect(PinnedIds.changing(one, eventId: "$c", isPinned: true) == ["$b", "$c"])
    #expect(PinnedIds.changing(one, eventId: "$b", isPinned: true) == ["$b"])
    #expect(PinnedIds.content([]) == #"{"pinned":[]}"#)
  }
}
