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

public struct ReportSupportMemory: Sendable {
  private struct Key: Hashable {
    let kind: ReportTargetKind
    let account: String
  }

  private var answers: [Key: ReportSupport] = [:]

  public init() {}

  public func support(_ kind: ReportTargetKind, account: String) -> ReportSupport {
    answers[Key(kind: kind, account: account)] ?? .unknown
  }

  public mutating func remember(_ support: ReportSupport, _ kind: ReportTargetKind, account: String)
  {
    guard support != .unknown else { return }
    answers[Key(kind: kind, account: account)] = support
  }
}

public protocol ReportRepository: Sendable {
  func roomReportSupport() async -> ReportSupport
  func personReportSupport() async -> ReportSupport
  func reportRoom(roomId: String, reason: String) async throws(ReportError)
  func reportPerson(userId: String, reason: String) async throws(ReportError)
  func inviter(roomId: String) async -> ReportedPerson?
}
