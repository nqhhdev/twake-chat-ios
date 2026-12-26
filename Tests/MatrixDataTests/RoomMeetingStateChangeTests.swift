import Domain
import Foundation
import Testing

@testable import MatrixData

@Suite(.serialized)
struct RoomMeetingStateChangeTests {
  final class Stub: URLProtocol, @unchecked Sendable {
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
        held = nil
        heldStarted = continuation
      }
      return started
    }

    static func releaseHeld() {
      let waiting = lock.withLock { held }
      waiting?.0.answer(waiting?.1 ?? "")
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
      let body: String? = Self.lock.withLock {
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

  private func state(eventId: String?) -> String {
    let content = eventId.map { #"{"event_id":"\#($0)"}"# } ?? "{}"
    return
      #"[{"type":"app.twake.chat.meeting","state_key":"one","origin_server_ts":1,"content":\#(content)}]"#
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

  @Test(.timeLimit(.minutes(1))) func aCancelledMeetingReachesTheCardsBeforeTheCacheExpires()
    async
  {
    _ = Stub.serve([state(eventId: "$card"), state(eventId: nil)])
    let store = store()
    let cards = MeetingCards()
    let first = await store.read(accountId: account, roomId: room, request: request)
    await cards.keep(RoomMeetingState.read(events: first?.events ?? []), roomId: room)
    var updates = await cards.updates().makeAsyncIterator()
    #expect(await updates.next() == room)
    await store.refreshMeetings(
      accountId: account, roomId: room, request: request, cards: cards)
    #expect(await cards.states(roomId: room).isEmpty)
    #expect(await updates.next() == room)
    let cached = await store.cached(accountId: account, roomId: room)
    #expect(meetings(cached).isEmpty)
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
