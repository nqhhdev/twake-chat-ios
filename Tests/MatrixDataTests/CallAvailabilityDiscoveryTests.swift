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
