import Domain
import Foundation
import Testing

@testable import MatrixData

@Suite(.serialized)
struct RoomStateStoreTests {
  final class Stub: URLProtocol {
    static let lock = NSLock()
    nonisolated(unsafe) static var requests: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
      Self.lock.lock()
      Self.requests.append(request)
      Self.lock.unlock()
      Thread.sleep(forTimeInterval: 0.05)
      let response = HTTPURLResponse(
        url: request.url!, statusCode: 200, httpVersion: nil,
        headerFields: ["Content-Type": "application/json"])!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Data(Self.body.utf8))
      client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    static let body = """
      [
        {"type":"m.room.member","state_key":"@a:example.org","content":{"membership":"join"}},
        {"type":"m.bot.commands","state_key":"@bot:example.org","content":{"commands":[
          {"syntax":"help","description":{"m.text":[{"body":"Shows help"}]}}]}},
        {"type":"im.ponies.room_emotes","state_key":"","content":{"pack":{"display_name":"Cats"},
          "images":{"happy":{"url":"mxc://example.org/happy"}}}},
        {"type":"app.twake.chat.gifs","state_key":"","content":{"enabled":false}}
      ]
      """
  }

  final class Clock: @unchecked Sendable {
    var date = Date(timeIntervalSince1970: 1_700_000_000)
    func now() -> Date { date }
  }

  private func session() -> URLSession {
    Stub.requests = []
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [Stub.self]
    configuration.urlCache = nil
    return URLSession(configuration: configuration)
  }

  private func request(room: String = "%21r%3Aexample.org") -> URLRequest {
    URLRequest(
      url: URL(string: "https://hs.example/_matrix/client/v3/rooms/\(room)/state")!)
  }

  private func fullStateCount() -> Int {
    Stub.lock.lock()
    defer { Stub.lock.unlock() }
    return Stub.requests.filter { RoomStateSnapshot.isFullState($0.url) }.count
  }

  @Test func openingARoomFetchesStateOnceAndAReopenOrThreadDoesNot() async {
    let clock = Clock()
    let store = RoomStateStore(session: session(), now: { clock.now() })
    let request = request()
    async let first = store.events(
      accountId: "@me:example.org", roomId: "!r:example.org", request: request)
    async let packs = store.events(
      accountId: "@me:example.org", roomId: "!r:example.org", request: request)
    async let gifs = store.events(
      accountId: "@me:example.org", roomId: "!r:example.org", request: request)
    let loaded = await first
    _ = await (packs, gifs)
    #expect(fullStateCount() == 1)
    let commands = RoomStateSnapshot.commandContents(in: loaded.events).flatMap {
      BotCommand.commands(botUserId: $0.bot, content: $0.content)
    }
    #expect(commands.map(\.name) == ["help"])
    #expect(commands.first?.description == "Shows help")
    let roomPacks = RoomStateSnapshot.roomPacks(in: loaded.events)
    #expect(roomPacks.map(\.key) == [""])
    let mapped = ImagePackMapper.pack(
      id: "room", content: roomPacks[0].content, fallbackName: "Chat stickers", source: { $0 })
    #expect(mapped?.name == "Cats")
    #expect(mapped?.stickers.map(\.body) == ["happy"])
    #expect(
      ImagePackMapper.emotes(content: roomPacks[0].content, source: { $0 }).map(\.shortcode)
        == ["happy"])
    #expect(RoomStateSnapshot.gifsEnabled(loaded.events, type: "app.twake.chat.gifs") == false)
    _ = await store.events(accountId: "@me:example.org", roomId: "!r:example.org", request: request)
    #expect(fullStateCount() == 1)
    _ = await store.events(accountId: "@me:example.org", roomId: "!r:example.org", request: request)
    #expect(fullStateCount() == 1)
    let targeted = URL(
      string:
        "https://hs.example/_matrix/client/v3/rooms/%21r%3Aexample.org/state/im.ponies.room_emotes/"
    )
    #expect(!RoomStateSnapshot.isFullState(targeted))
    clock.date = clock.date.addingTimeInterval(RoomStateSnapshot.lifetime + 1)
    _ = await store.events(accountId: "@me:example.org", roomId: "!r:example.org", request: request)
    #expect(fullStateCount() == 2)
    await store.invalidate(accountId: "@me:example.org", roomId: "!r:example.org")
    _ = await store.events(accountId: "@me:example.org", roomId: "!r:example.org", request: request)
    #expect(fullStateCount() == 3)
  }
}

@Suite(.serialized)
struct ImagePackCacheTests {
  final class Starts: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func bump() {
      lock.lock()
      count += 1
      lock.unlock()
    }
    var value: Int {
      lock.lock()
      defer { lock.unlock() }
      return count
    }
  }

  @Test func stickersAndEmotesShareOnePackLoad() async {
    let cache = ImagePackCache()
    let starts = Starts()
    let pack = ImagePackContent(id: "user", content: ["images": [:]], fallbackName: "Mine")
    async let stickers = cache.roomPacks(accountId: "@me:example.org", roomId: "!r:example.org") {
      starts.bump()
      try? await Task.sleep(for: .milliseconds(40))
      return [pack]
    }
    async let emotes = cache.roomPacks(accountId: "@me:example.org", roomId: "!r:example.org") {
      starts.bump()
      try? await Task.sleep(for: .milliseconds(40))
      return [pack]
    }
    let (left, right) = await (stickers, emotes)
    #expect(left.map(\.id) == ["user"])
    #expect(right.map(\.id) == ["user"])
    #expect(starts.value == 1)
  }

  @Test func foreignPacksReloadOnlyWhenTheAccountDataChanges() async {
    let cache = ImagePackCache()
    let starts = Starts()
    let pack = ImagePackContent(id: "room:!o:example.org:", content: [:], fallbackName: "Stickers")
    let load: @Sendable () async -> [ImagePackContent] = {
      starts.bump()
      return [pack]
    }
    _ = await cache.foreignPacks(
      accountId: "@me:example.org", accountData: #"{"rooms":{}}"#, load: load)
    _ = await cache.foreignPacks(
      accountId: "@me:example.org", accountData: #"{"rooms":{}}"#, load: load)
    #expect(starts.value == 1)
    _ = await cache.foreignPacks(
      accountId: "@me:example.org", accountData: #"{"rooms":{"!o:example.org":{}}}"#, load: load)
    #expect(starts.value == 2)
  }
}

struct PinnedEventsTests {
  final class Flight: @unchecked Sendable {
    private let lock = NSLock()
    private var current = 0
    private(set) var max = 0
    func enter() {
      lock.lock()
      current += 1
      if current > max { max = current }
      lock.unlock()
    }
    func leave() {
      lock.lock()
      current -= 1
      lock.unlock()
    }
  }

  @Test func sixPinnedIdsStayWithinFourInFlightAndKeepOrder() async {
    let flight = Flight()
    let ids = ["a", "b", "c", "d", "e", "f"]
    let loaded = await PinnedEvents.load(ids: ids) { id in
      flight.enter()
      try? await Task.sleep(for: .milliseconds(80))
      flight.leave()
      return id == "c" ? nil : id
    }
    #expect(loaded == ["a", "b", "d", "e", "f"])
    #expect(flight.max <= 4)
    #expect(flight.max >= 2)
  }
}
