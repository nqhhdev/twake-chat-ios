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

private actor FakePinServer {
  private(set) var pins: [String]?
  private(set) var writes = 0
  private var hangingWrites: Int

  init(pins: [String]?, hangingWrites: Int = 0) {
    self.pins = pins
    self.hangingWrites = hangingWrites
  }

  func read() async -> [String]? {
    let current = pins
    try? await Task.sleep(for: .milliseconds(50))
    return current
  }

  func write(_ next: [String]) async {
    if hangingWrites > 0 {
      hangingWrites -= 1
      try? await Task.sleep(for: .seconds(600))
      return
    }
    pins = next
    writes += 1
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

  private func proxy(
    _ server: FakePinServer, limit: Duration = .seconds(30)
  ) async -> TimelineProxy {
    let repository = MatrixAuthenticationRepository.forTests(
      storeDirectory: FileManager.default.temporaryDirectory.appending(path: "store-\(UUID())"),
      sessionStore: KeychainSessionStore(
        service: "app.twake.ios.chat.tests.pinned", accessGroup: "tests",
        items: InMemoryKeychainItems()))
    let proxy = TimelineProxy(roomId: "!\(UUID()):example.org", authentication: repository)
    await proxy.substitute(
      pinnedServer: PinnedServer(
        accountId: "@me:example.org", limit: limit,
        read: { await server.read() },
        write: { (ids: [String]) async throws(TimelineError) -> Void in await server.write(ids) }))
    return proxy
  }

  @Test func twoOverlappingPinsBothStay() async throws {
    let server = FakePinServer(pins: ["$x"])
    let proxy = await proxy(server)

    async let first: Void = proxy.setPinned(true, eventId: "$a")
    async let second: Void = proxy.setPinned(true, eventId: "$b")
    _ = try await (first, second)

    #expect(await server.pins?.sorted() == ["$a", "$b", "$x"])
  }

  @Test func aFailedReadWritesNothing() async {
    let server = FakePinServer(pins: nil)
    let proxy = await proxy(server)

    await #expect(throws: TimelineError.requestFailed) {
      try await proxy.setPinned(true, eventId: "$a")
    }

    #expect(await server.writes == 0)
  }

  @Test func aHungWriteEndsAndLaterPinsGoOn() async throws {
    let server = FakePinServer(pins: [], hangingWrites: 1)
    let proxy = await proxy(server, limit: .seconds(5))

    await #expect(throws: TimelineError.requestFailed) {
      try await proxy.setPinned(true, eventId: "$a")
    }
    try await proxy.setPinned(true, eventId: "$b")

    #expect(await server.pins == ["$b"])
  }

  @Test func anotherAccountDoesNotWaitForAHungChange() async {
    let writes = PinnedWrites()
    let (hung, release) = AsyncStream<Void>.makeStream()
    let first = Task {
      await writes.run(account: "@a:example.org", room: "!r", limit: .seconds(30), expired: false) {
        for await _ in hung { break }
        return true
      }
    }

    let second = await writes.run(
      account: "@b:example.org", room: "!r", limit: .seconds(30), expired: false
    ) { true }

    #expect(second)
    release.finish()
    _ = await first.value
  }

  @Test func closingTheProxyEndsItsStreams() async throws {
    let repository = MatrixAuthenticationRepository.forTests(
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

  @Test(arguments: [
    (500, "{}"),
    (404, "{}"),
    (404, #"{"errcode":"M_UNRECOGNIZED"}"#),
    (200, #"{"pinned":"$a"}"#),
    (200, #"{"pinned":["$a",1]}"#),
    (200, #"{"pinned":null}"#),
    (200, "not json"),
  ])
  func anAnswerThatIsNotAListOfPinsIsNotRead(status: Int, body: String) {
    #expect(PinnedIds.read(status: status, data: Data(body.utf8)) == nil)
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
