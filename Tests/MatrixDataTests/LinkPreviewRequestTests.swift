import Domain
import DomainTestSupport
import Foundation
import Testing
import os

@testable import MatrixData

@Suite(.serialized)
struct LinkPreviewRequestTests {
  final class Server: URLProtocol {
    struct State {
      var asked: [URL] = []
      var stopped = 0
      var status = 200
      var answers = true
    }

    static let state = OSAllocatedUnfairLock(initialState: State())
    private static let lock = NSLock()
    nonisolated(unsafe) private static var held: [Server] = []

    static func release() {
      let waiting = lock.withLock {
        defer { held = [] }
        return held
      }
      for server in waiting { server.answer(status: 200) }
    }

    static func dropHeld() {
      lock.withLock { held = [] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
      guard let url = request.url else { return }
      let (status, answers) = Self.state.withLock { state in
        state.asked.append(url)
        return (state.status, state.answers)
      }
      guard answers else {
        Self.lock.withLock { Self.held.append(self) }
        return
      }
      answer(status: status)
    }

    private func answer(status: Int) {
      guard let url = request.url,
        let response = HTTPURLResponse(
          url: url, statusCode: status, httpVersion: nil, headerFields: nil)
      else { return }
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Data(#"{"og:title":"Twake"}"#.utf8))
      client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {
      Self.state.withLock { $0.stopped += 1 }
    }
  }

  private let link = URL(string: "https://twake.app/page")!
  private let homeserver = URL(string: "https://matrix.example.org")!

  private final class Device: Sendable {
    private let state = OSAllocatedUnfairLock(
      initialState: (userId: "@me:example.org", time: ContinuousClock.now))

    var userId: String {
      get { state.withLock { $0.userId } }
      set { state.withLock { $0.userId = newValue } }
    }
    var time: ContinuousClock.Instant { state.withLock { $0.time } }

    func advance(by duration: Duration) {
      state.withLock { $0.time = $0.time.advanced(by: duration) }
    }
  }

  private func proxy(
    unencrypted: Bool = true, status: Int = 200, answers: Bool = true, device: Device = Device()
  ) -> LinkPreviewProxy {
    Server.dropHeld()
    Server.state.withLock { $0 = Server.State(status: status, answers: answers) }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [Server.self]
    let server = homeserver
    return LinkPreviewProxy(
      session: URLSession(configuration: configuration),
      isUnencrypted: { _ in unencrypted },
      account: { .init(homeserver: server, userId: device.userId, accessToken: "token") },
      now: { device.time })
  }

  private var asked: [URL] { Server.state.withLock { $0.asked } }

  private func answerFromNowOn(status: Int = 200) {
    Server.state.withLock {
      $0.status = status
      $0.answers = true
    }
  }

  @Test func anEncryptedRoomSendsNothing() async {
    let previews = proxy(unencrypted: false)
    #expect(await previews.preview(of: link, inRoom: "!r") == nil)
    #expect(asked.isEmpty)
  }

  @Test func onlyTheHomeserverIsAskedAndOncePerLink() async {
    let previews = proxy()
    async let first = previews.preview(of: link, inRoom: "!r")
    async let second = previews.preview(of: link, inRoom: "!r")
    let answers = await [first, second, previews.preview(of: link, inRoom: "!r")]
    #expect(answers.map { $0?.title } == ["Twake", "Twake", "Twake"])
    #expect(asked.map { $0.host() } == ["matrix.example.org"])
  }

  @Test func aLinkTheServerRefusesIsNotAskedAgain() async {
    let device = Device()
    let previews = proxy(status: 403, device: device)
    #expect(await previews.preview(of: link, inRoom: "!r") == nil)
    device.advance(by: .seconds(61))
    #expect(await previews.preview(of: link, inRoom: "!r") == nil)
    #expect(asked.count == 1)
  }

  @Test(arguments: [408, 429, 500, 503])
  func aTemporaryFailureIsAskedAgainAfterAMinute(status: Int) async {
    let device = Device()
    let previews = proxy(status: status, device: device)
    #expect(await previews.preview(of: link, inRoom: "!r") == nil)
    answerFromNowOn()
    device.advance(by: .seconds(59))
    #expect(await previews.preview(of: link, inRoom: "!r") == nil)
    #expect(asked.count == 1)
    device.advance(by: .seconds(2))
    #expect(await previews.preview(of: link, inRoom: "!r")?.title == "Twake")
    #expect(asked.count == 2)
  }

  @Test func aCancelledRequestStopsAndTheLinkCanBeAskedAgain() async {
    let previews = proxy(answers: false)
    let row = Task { await previews.preview(of: link, inRoom: "!r") }
    await waitUntil { asked.count == 1 }
    row.cancel()
    #expect(await row.value == nil)
    await waitUntil { Server.state.withLock { $0.stopped } > 0 }

    answerFromNowOn()
    #expect(await previews.preview(of: link, inRoom: "!r")?.title == "Twake")
    #expect(asked.count == 2)
  }

  @Test func oneRowLeavingDoesNotTakeTheCardFromTheOther() async {
    let previews = proxy(answers: false)
    let leaving = Task { await previews.preview(of: link, inRoom: "!r") }
    let staying = Task { await previews.preview(of: link, inRoom: "!r") }
    await waitUntil { await previews.waiterCount(of: link) == 2 && asked.count == 1 }
    leaving.cancel()
    await waitUntil { await previews.waiterCount(of: link) == 1 }
    Server.release()
    #expect(await staying.value?.title == "Twake")
    _ = await leaving.value
    #expect(asked.count == 1)
  }

  @Test func signingOutStopsTheRequestsAndEmptiesTheCache() async throws {
    let previews = proxy()
    #expect(await previews.preview(of: link, inRoom: "!r") != nil)
    let slow = try #require(URL(string: "https://twake.app/slow"))
    Server.state.withLock { $0.answers = false }
    let row = Task { await previews.preview(of: slow, inRoom: "!r") }
    await waitUntil { asked.count == 2 }
    await previews.forget()
    #expect(await row.value == nil)

    answerFromNowOn()
    #expect(await previews.preview(of: slow, inRoom: "!r") != nil)
    #expect(await previews.preview(of: link, inRoom: "!r") != nil)
    #expect(asked.count == 4)
  }

  @Test func anotherAccountIsNotServedFromTheCache() async {
    let device = Device()
    let previews = proxy(device: device)
    _ = await previews.preview(of: link, inRoom: "!r")
    device.userId = "@other:example.org"
    _ = await previews.preview(of: link, inRoom: "!r")
    #expect(asked.count == 2)
  }

  @Test func theOldestLinkLeavesAFullCache() async throws {
    let previews = proxy()
    let links = try (0...LinkPreviewProxy.capacity).map {
      try #require(URL(string: "https://twake.app/\($0)"))
    }
    for url in links { _ = await previews.preview(of: url, inRoom: "!r") }
    #expect(asked.count == 201)
    _ = await previews.preview(of: links[200], inRoom: "!r")
    #expect(asked.count == 201)
    _ = await previews.preview(of: links[0], inRoom: "!r")
    #expect(asked.count == 202)
  }

  @Test func nothingIsKeptOnDisk() {
    let configuration = LinkPreviewProxy.sessionConfiguration
    #expect(configuration.urlCache == nil)
  }
}
