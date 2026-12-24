import Domain
import Foundation

public final class FakeReportRepository: ReportRepository, @unchecked Sendable {
  private let lock = NSLock()
  private var _roomSupport = ReportSupport.supported
  private var _personSupport = ReportSupport.unknown
  private var _error: ReportError?
  private var _inviter: ReportedPerson?
  private var _reports: [String] = []
  private var _account = "@me:example.org"
  private var memory = ReportMemory()

  public init() {}

  public var roomSupport: ReportSupport {
    get { lock.withLock { _roomSupport } }
    set { lock.withLock { _roomSupport = newValue } }
  }
  public var personSupport: ReportSupport {
    get { lock.withLock { _personSupport } }
    set { lock.withLock { _personSupport = newValue } }
  }
  public var error: ReportError? {
    get { lock.withLock { _error } }
    set { lock.withLock { _error = newValue } }
  }
  public var invitedBy: ReportedPerson? {
    get { lock.withLock { _inviter } }
    set { lock.withLock { _inviter = newValue } }
  }
  public var reports: [String] { lock.withLock { _reports } }
  public var account: String {
    get { lock.withLock { _account } }
    set { lock.withLock { _account = newValue } }
  }

  public func remainingSteps(of target: ReportTarget) async -> [ReportFollowUp] {
    lock.withLock { memory.remaining(of: target, account: _account) }
  }

  public func keptTargets() async -> [ReportTarget] {
    lock.withLock { memory.keptTargets(account: _account) }
  }

  public func keepRemaining(_ steps: [ReportFollowUp], of target: ReportTarget) async {
    lock.withLock { memory.keep(steps, of: target, account: _account) }
  }

  public func roomReportSupport() async -> ReportSupport { roomSupport }
  public func personReportSupport() async -> ReportSupport { personSupport }

  public func reportRoom(roomId: String, reason: String) async throws(ReportError) {
    lock.withLock { _reports.append("room \(roomId) \(reason)") }
    if let error { throw error }
  }

  public func reportPerson(userId: String, reason: String) async throws(ReportError) {
    lock.withLock { _reports.append("person \(userId) \(reason)") }
    if let error { throw error }
  }

  public func inviter(roomId: String) async -> ReportedPerson? { invitedBy }
}
