import AppShared
import Domain
import Foundation
import Testing

@testable import MatrixData

@Suite(.serialized)
struct CallAvailabilityDiscoveryTests {
  private final class Offline: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
      client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
  }

  private final class Status: URLProtocol {
    nonisolated(unsafe) static var answer = (status: 404, body: "{}")

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
      let response = HTTPURLResponse(
        url: request.url!, statusCode: Self.answer.status, httpVersion: nil, headerFields: nil)!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Data(Self.answer.body.utf8))
      client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
  }

  @Test(arguments: [
    (404, "{}", CallAvailability.unavailable),
    (200, "{}", .unavailable),
    (500, "{}", .unknown),
    (200, "<html>", .unknown),
  ])
  func onlyADefinitiveAnswerIsKnown(status: Int, body: String, expected: CallAvailability) async {
    Status.answer = (status, body)
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [Status.self]
    let source = ElementCallAvailability(session: URLSession(configuration: configuration))
    #expect(await source.availability(forUserId: "@me:example.org") == expected)
  }

  @Test func anOfflineDiscoveryLeavesStoredAvailability() async throws {
    let suite = "CallAvailabilityDiscoveryTests-\(UUID().uuidString)"
    defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
    let calls = try #require(AccountCallAvailability(suiteName: suite))
    calls.record(true, for: .legacy)
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [Offline.self]
    let source = ElementCallAvailability(session: URLSession(configuration: configuration))
    let value = await source.availability(forUserId: "@me:example.org")
    #expect(value == .unknown)
    calls.recordKnown(value.knownAvailable, for: .legacy)
    #expect(calls.isAvailable(for: .legacy))
  }
}
