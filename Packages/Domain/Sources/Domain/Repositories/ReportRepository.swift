import Foundation

public enum ReportSupport: Sendable, Equatable {
  case supported
  case unsupported
  case unknown
}

public enum ReportTargetKind: Sendable, Equatable, Hashable {
  case room
  case person
}

public enum ReportError: Error, Sendable, Equatable {
  case notSignedIn
  case unsupported
  case requestFailed

  public init(serverCode: String) {
    self = serverCode == "M_UNRECOGNIZED" ? .unsupported : .requestFailed
  }
}

public struct ReportedPerson: Sendable, Equatable {
  public let id: String
  public let name: String

  public init(id: String, name: String) {
    self.id = id
    self.name = name
  }
}

public enum ReportTarget: Sendable, Equatable, Hashable {
  case room(String)
  case invitation(roomId: String, inviterId: String?)
  case person(String)
}

public enum ReportFollowUp: Sendable, Equatable {
  case leave
  case decline
  case block
}

public struct ReportMemory: Sendable {
  private struct SupportKey: Hashable {
    let kind: ReportTargetKind
    let account: String
  }

  private struct TargetKey: Hashable {
    let target: ReportTarget
    let account: String
  }

  private var answers: [SupportKey: ReportSupport] = [:]
  private var unfinished: [TargetKey: [ReportFollowUp]] = [:]

  public init() {}

  public func support(_ kind: ReportTargetKind, account: String) -> ReportSupport {
    answers[SupportKey(kind: kind, account: account)] ?? .unknown
  }

  public mutating func remember(_ support: ReportSupport, _ kind: ReportTargetKind, account: String)
  {
    guard support != .unknown else { return }
    answers[SupportKey(kind: kind, account: account)] = support
  }

  public func remaining(of target: ReportTarget, account: String) -> [ReportFollowUp] {
    unfinished[TargetKey(target: target, account: account)] ?? []
  }

  public mutating func keep(_ steps: [ReportFollowUp], of target: ReportTarget, account: String) {
    unfinished[TargetKey(target: target, account: account)] = steps.isEmpty ? nil : steps
  }

  public mutating func forget() {
    answers = [:]
    unfinished = [:]
  }
}

public protocol ReportRepository: Sendable {
  func roomReportSupport() async -> ReportSupport
  func personReportSupport() async -> ReportSupport
  func reportRoom(roomId: String, reason: String) async throws(ReportError)
  func reportPerson(userId: String, reason: String) async throws(ReportError)
  func inviter(roomId: String) async -> ReportedPerson?
  func remainingSteps(of target: ReportTarget) async -> [ReportFollowUp]
  func keepRemaining(_ steps: [ReportFollowUp], of target: ReportTarget) async
}
