import Domain
import Foundation
import MatrixRustSDK

public actor ReportProxy: ReportRepository {
  private let client: @Sendable () async -> Client?
  private var memory = ReportSupportMemory()

  public init(authentication: MatrixAuthenticationRepository) {
    client = { await authentication.clientProxy?.client }
  }

  public func roomReportSupport() async -> ReportSupport {
    guard let client = await client(), let account = try? client.userId() else { return .unknown }
    let known = memory.support(.room, account: account)
    guard known == .unknown else { return known }
    guard let isSupported = try? await client.isReportRoomApiSupported() else { return .unknown }
    memory.remember(isSupported ? .supported : .unsupported, .room, account: account)
    return memory.support(.room, account: account)
  }

  public func personReportSupport() async -> ReportSupport {
    guard let client = await client(), let account = try? client.userId() else { return .unknown }
    return memory.support(.person, account: account)
  }

  public func reportRoom(roomId: String, reason: String) async throws(ReportError) {
    guard let client = await client(), let account = try? client.userId() else {
      throw .notSignedIn
    }
    guard let room = try? client.getRoom(roomId: roomId) else { throw .requestFailed }
    do {
      try await room.reportRoom(reason: reason)
    } catch {
      throw failure(error, .room, account: account)
    }
  }

  public func reportPerson(userId: String, reason: String) async throws(ReportError) {
    guard let client = await client(), let account = try? client.userId() else {
      throw .notSignedIn
    }
    do {
      try await client.reportUser(userId: userId, reason: reason)
    } catch {
      throw failure(error, .person, account: account)
    }
    memory.remember(.supported, .person, account: account)
  }

  public func inviter(roomId: String) async -> ReportedPerson? {
    guard let room = try? await client()?.getRoom(roomId: roomId),
      let member = try? await room.inviter()
    else { return nil }
    let name = member.displayName.flatMap { $0.isEmpty ? nil : $0 }
    return ReportedPerson(id: member.userId, name: name ?? member.userId)
  }

  static func map(_ error: any Error) -> ReportError {
    guard case ClientError.MatrixApi(_, let code, _, _) = error else { return .requestFailed }
    return ReportError(serverCode: code)
  }

  private func failure(_ error: any Error, _ kind: ReportTargetKind, account: String)
    -> ReportError
  {
    let mapped = Self.map(error)
    if mapped == .unsupported { memory.remember(.unsupported, kind, account: account) }
    return mapped
  }
}
