import Domain
import Foundation
import Testing

@testable import MatrixData

@Suite(.serialized)
struct RoomMeetingStateChangeTests {
  final class Stub: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var bodies: [String] = []
    nonisolated(unsafe) private static var holdsFirst = false
    nonisolated(unsafe) private static var held: (Stub, String)?
    nonisolated(unsafe) private static var heldStarted: AsyncStream<Void>.Continuation?

    static func serve(_ answers: [String], holdingFirst: Bool = false) -> AsyncStream<Void> {
      let (started, continuation) = AsyncStream<Void>.makeStream()
      lock.withLock {
        bodies = answers
        holdsFirst = holdingFirst
        served = 0
        held = nil
        heldStarted = continuation
      }
      return started
    }

    nonisolated(unsafe) private static var served = 0

    static var requestCount: Int {
      lock.lock()
      defer { lock.unlock() }
      return served
    }

    static func releaseHeld() {
      lock.lock()
      let waiting = held
      lock.unlock()
      waiting?.0.answer(waiting?.1 ?? "")
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
      let body: String? = Self.lock.withLock {
        Self.served += 1
        let next = Self.bodies.isEmpty ? "[]" : Self.bodies.removeFirst()
        guard Self.holdsFirst else { return next }
        Self.holdsFirst = false
        Self.held = (self, next)
        Self.heldStarted?.yield()
        return nil
      }
      if let body { answer(body) }
    }

    override func stopLoading() {}

    private func answer(_ body: String) {
      let response = HTTPURLResponse(
        url: request.url!, statusCode: 200, httpVersion: nil,
        headerFields: ["Content-Type": "application/json"])!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Data(body.utf8))
      client?.urlProtocolDidFinishLoading(self)
    }
  }

  private let account = "@me:example.org"
  private let room = "!r:example.org"

  private var request: URLRequest {
    URLRequest(url: URL(string: "https://hs.example/_matrix/client/v3/rooms/r/state")!)
  }

  private func state(eventId: String?, id: String = "$s1", key: String = "one") -> String {
    let content = eventId.map { #"{"event_id":"\#($0)"}"# } ?? "{}"
    let head = #""type":"app.twake.chat.meeting","state_key":"\#(key)","event_id":"\#(id)""#
    return #"[{\#(head),"origin_server_ts":1,"content":\#(content)}]"#
  }

  private func mark(_ id: String, key: String = "one") -> MeetingStateMark {
    MeetingStateMark(stateKey: key, eventId: id)
  }

  private func refresh(
    _ marks: [MeetingStateMark], in store: RoomStateStore, cards: MeetingCards
  ) async {
    await store.refreshMeetings(
      marks, accountId: account, roomId: room, request: request, cards: cards)
  }

  private func store() -> RoomStateStore {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [Stub.self]
    configuration.urlCache = nil
    return RoomStateStore(
      session: URLSession(configuration: configuration), notifications: NotificationCenter())
  }

  private func meetings(_ read: RoomStateEvents?) -> [RoomMeetingState.Content] {
    RoomMeetingState.read(events: read?.events ?? []).map(\.content)
  }

  @Test func theFirstItemsAskOnceAndNotAtAllForAStateAlreadyHeld() async {
    _ = Stub.serve([state(eventId: "$card")])
    let store = store()
    let cards = MeetingCards()
    var marks = MeetingStateMarks()
    let first = marks.apply([.reset([nil, mark("$s1")])])
    #expect(first == [mark("$s1")])
    await refresh(first, in: store, cards: cards)
    #expect(Stub.requestCount == 1)
    #expect(await cards.states(roomId: room).map(\.content) == [.pointer(eventId: "$card")])
    var reopened = MeetingStateMarks()
    await refresh(reopened.apply([.reset([mark("$s1")])]), in: store, cards: cards)
    #expect(Stub.requestCount == 1)
  }

  @Test func aChangeMadeWhileTheRoomWasClosedIsFoundOnOpening() async {
    _ = Stub.serve([state(eventId: "$card"), state(eventId: nil, id: "$s2")])
    let store = store()
    let cards = MeetingCards()
    _ = await store.read(accountId: account, roomId: room, request: request)
    var marks = MeetingStateMarks()
    await refresh(marks.apply([.reset([mark("$s2")])]), in: store, cards: cards)
    #expect(Stub.requestCount == 2)
    #expect(await cards.states(roomId: room).isEmpty)
  }

  @Test func aPageOfHistoryAndAReplayAfterAResetReportNothing() {
    var marks = MeetingStateMarks()
    #expect(marks.apply([.reset([mark("$s3"), nil])]) == [mark("$s3")])
    #expect(marks.apply([.pushFront(mark("$s2")), .insert(index: 0, mark("$s1"))]).isEmpty)
    #expect(marks.apply([.clear, .append([mark("$s2"), mark("$s3"), nil])]).isEmpty)
    #expect(marks.apply([.reset([mark("$s3")])]).isEmpty)
    #expect(marks.apply([.pushFront(mark("$o1", key: "two"))]) == [mark("$o1", key: "two")])
  }

  @Test func aLiveChangeReachesTheCardsBeforeTheCacheExpires() async {
    _ = Stub.serve([state(eventId: "$card"), state(eventId: nil, id: "$s2")])
    let store = store()
    let cards = MeetingCards()
    var marks = MeetingStateMarks()
    await refresh(marks.apply([.reset([mark("$s1")])]), in: store, cards: cards)
    var updates = await cards.updates().makeAsyncIterator()
    #expect(await updates.next() == room)
    await refresh(marks.apply([.pushBack(mark("$s2"))]), in: store, cards: cards)
    #expect(Stub.requestCount == 2)
    #expect(await cards.states(roomId: room).isEmpty)
    #expect(await updates.next() == room)
    #expect(meetings(await store.cached(accountId: account, roomId: room)).isEmpty)
  }

  @Test(.timeLimit(.minutes(1))) func changesDuringARefreshAskOnceMoreAndTheLastWins() async {
    let started = Stub.serve(
      [state(eventId: "$old"), state(eventId: "$new", id: "$s3")], holdingFirst: true)
    let store = store()
    let cards = MeetingCards()
    let running = Task { await refresh([mark("$s1")], in: store, cards: cards) }
    for await _ in started { break }
    await refresh([mark("$s2")], in: store, cards: cards)
    await refresh([mark("$s3")], in: store, cards: cards)
    #expect(Stub.requestCount == 1)
    Stub.releaseHeld()
    await running.value
    #expect(Stub.requestCount == 2)
    #expect(await cards.states(roomId: room).map(\.content) == [.pointer(eventId: "$new")])
  }

  @Test(.timeLimit(.minutes(1))) func aReadStartedBeforeAChangeIsNotGivenToLaterReaders() async {
    let started = Stub.serve(
      [state(eventId: "$old"), state(eventId: "$new")], holdingFirst: true)
    let store = store()
    let request = request
    let earlier = Task { [store, account, room] in
      await store.read(accountId: account, roomId: room, request: request)
    }
    for await _ in started { break }
    await store.invalidate(accountId: account, roomId: room)
    let later = await store.read(accountId: account, roomId: room, request: request)
    #expect(meetings(later) == [.pointer(eventId: "$new")])
    Stub.releaseHeld()
    #expect(meetings(await earlier.value) == [.pointer(eventId: "$new")])
    let cached = await store.cached(accountId: account, roomId: room)
    #expect(meetings(cached) == [.pointer(eventId: "$new")])
  }
}
