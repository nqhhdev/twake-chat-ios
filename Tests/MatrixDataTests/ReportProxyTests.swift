import Domain
import Foundation
import Testing

@testable import MatrixData

struct ReportProxyTests {
  private final class Server: ReportServer, @unchecked Sendable {
    private let lock = NSLock()
    private var _account = "@a:example.org"
    private var _supported: Bool?
    private var _error: ReportError?
    private var _asked = 0

    var accountId: String {
      get { lock.withLock { _account } }
      set { lock.withLock { _account = newValue } }
    }
    var supported: Bool? {
      get { lock.withLock { _supported } }
      set { lock.withLock { _supported = newValue } }
    }
    var error: ReportError? {
      get { lock.withLock { _error } }
      set { lock.withLock { _error = newValue } }
    }
    var asked: Int { lock.withLock { _asked } }

    func account() async -> String? { accountId }

    func isReportRoomSupported() async throws -> Bool {
      lock.withLock { _asked += 1 }
      guard let supported else { throw ReportError.requestFailed }
      return supported
    }

    func reportRoom(roomId: String, reason: String) async throws(ReportError) {
      if let error { throw error }
    }

    func reportPerson(userId: String, reason: String) async throws(ReportError) {
      if let error { throw error }
    }

    func inviter(roomId: String) async -> ReportedPerson? { nil }
  }

  @Test func aFailedCheckIsNotKept() async {
    let server = Server()
    let proxy = ReportProxy(server: server)
    #expect(await proxy.roomReportSupport() == .unknown)
    server.supported = true
    #expect(await proxy.roomReportSupport() == .supported)
    #expect(server.asked == 2)
  }

  @Test func aDefiniteAnswerIsKeptForItsAccountOnly() async {
    let server = Server()
    server.supported = false
    let proxy = ReportProxy(server: server)
    #expect(await proxy.roomReportSupport() == .unsupported)
    server.supported = true
    #expect(await proxy.roomReportSupport() == .unsupported)
    server.accountId = "@b:other.org"
    #expect(await proxy.roomReportSupport() == .supported)
  }

  @Test func onlyAnUnrecognizedReportMarksThePersonReportUnsupported() async {
    let server = Server()
    let proxy = ReportProxy(server: server)
    server.error = .requestFailed
    try? await proxy.reportPerson(userId: "@x:example.org", reason: "")
    #expect(await proxy.personReportSupport() == .unknown)
    server.error = .unsupported
    try? await proxy.reportPerson(userId: "@x:example.org", reason: "")
    #expect(await proxy.personReportSupport() == .unsupported)
  }

  @Test func signOutForgetsWhatWasRemembered() async {
    let server = Server()
    server.supported = true
    let proxy = ReportProxy(server: server)
    _ = await proxy.roomReportSupport()
    await proxy.keepRemaining([.leave], of: .room("!r"))
    await proxy.forget()
    server.supported = nil
    #expect(await proxy.roomReportSupport() == .unknown)
    #expect(await proxy.remainingSteps(of: .room("!r")).isEmpty)
  }
}
