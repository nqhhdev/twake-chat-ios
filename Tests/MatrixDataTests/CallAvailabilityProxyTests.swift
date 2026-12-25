import Domain
import Foundation
import Testing
import os

@testable import MatrixData

struct CallAvailabilityProxyTests {
  private final class WellKnown: URLProtocol {
    static let state = OSAllocatedUnfairLock(initialState: [String: (up: Bool, asked: Int)]())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
      guard let url = request.url, let host = url.host() else { return }
      let isClient = url.lastPathComponent == "client"
      let up = Self.state.withLock { state in
        var server = state[host] ?? (false, 0)
        if isClient { server.asked += 1 }
        state[host] = server
        return server.up
      }
      let status = up ? (isClient ? 200 : 404) : 500
      let body = """
        {"org.matrix.msc4143.rtc_foci":[{"type":"livekit",\
        "livekit_service_url":"https://livekit.example.org"}]}
        """
      if let response = HTTPURLResponse(
        url: url, statusCode: status, httpVersion: nil, headerFields: nil)
      {
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      }
      client?.urlProtocol(self, didLoad: Data(body.utf8))
      client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
  }

  private struct NoAssertions: BackgroundAssertions {
    func begin(_ name: String) -> @MainActor @Sendable () -> Void { {} }
  }

  private func proxy(host: String) -> ElementCallProxy {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [WellKnown.self]
    return ElementCallProxy(
      clientProxy: { nil }, fallbackURL: nil, clientId: "test", background: NoAssertions(),
      clock: ContinuousClock(),
      discovery: ElementCallDiscovery(session: URLSession(configuration: configuration)),
      account: { "@a:\(host)" })
  }

  private func asked(_ host: String) -> Int {
    WellKnown.state.withLock { $0[host]?.asked ?? 0 }
  }

  @Test func onlyAPassiveAskIsHeldAfterAFailure() async {
    let host = "held.example.org"
    let calls = proxy(host: host)
    #expect(await calls.passiveAvailability() == .unknown)
    WellKnown.state.withLock { $0[host]?.up = true }

    #expect(await calls.passiveAvailability() == .unknown)
    #expect(asked(host) == 1)

    #expect(await calls.availability() == .available)
    #expect(await calls.passiveAvailability() == .available)
    #expect(asked(host) == 2)
  }
}
