import Domain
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

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
      guard let url = request.url else { return }
      let (status, answers) = Self.state.withLock { state in
        state.asked.append(url)
        return (state.status, state.answers)
      }
      guard answers,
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

  private func proxy(unencrypted: Bool = true, status: Int = 200, answers: Bool = true)
    -> LinkPreviewProxy
  {
    Server.state.withLock { $0 = Server.State(status: status, answers: answers) }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [Server.self]
    let server = homeserver
    return LinkPreviewProxy(
      session: URLSession(configuration: configuration),
      isUnencrypted: { _ in unencrypted },
      account: { .init(homeserver: server, accessToken: "token") })
  }

  private var asked: [URL] { Server.state.withLock { $0.asked } }

  private func wait(until condition: () -> Bool) async {
    for _ in 0..<5_000 where !condition() {
      try? await Task.sleep(for: .milliseconds(1))
    }
    #expect(condition())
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

  @Test func aFailedLinkIsNotAskedAgain() async {
    let previews = proxy(status: 500)
    #expect(await previews.preview(of: link, inRoom: "!r") == nil)
    #expect(await previews.preview(of: link, inRoom: "!r") == nil)
    #expect(asked.count == 1)
  }

  @Test func aCancelledRequestStopsAndTheLinkCanBeAskedAgain() async {
    let previews = proxy(answers: false)
    let row = Task { await previews.preview(of: link, inRoom: "!r") }
    await wait { asked.count == 1 }
    row.cancel()
    #expect(await row.value == nil)
    await wait { Server.state.withLock { $0.stopped } > 0 }

    Server.state.withLock { $0.answers = true }
    #expect(await previews.preview(of: link, inRoom: "!r")?.title == "Twake")
    #expect(asked.count == 2)
  }
}
