import Domain
import Foundation
import MatrixRustSDK

protocol ReportServer: Sendable {
  func account() async -> String?
  func isReportRoomSupported() async throws -> Bool
  func reportRoom(roomId: String, reason: String) async throws(ReportError)
  func reportPerson(userId: String, reason: String) async throws(ReportError)
  func inviter(roomId: String) async -> ReportedPerson?
}

public actor ReportProxy: ReportRepository {
  private let server: any ReportServer
  private var memory = ReportMemory()

  public init(authentication: MatrixAuthenticationRepository) {
    server = SDKReportServer(client: { await authentication.clientProxy?.client })
  }

  init(server: any ReportServer) {
    self.server = server
  }

  public func forget() {
    memory.forget()
  }

  public func roomReportSupport() async -> ReportSupport {
    guard let account = await server.account() else { return .unknown }
    let known = memory.support(.room, account: account)
    guard known == .unknown else { return known }
    guard let isSupported = try? await server.isReportRoomSupported() else { return .unknown }
    memory.remember(isSupported ? .supported : .unsupported, .room, account: account)
    return memory.support(.room, account: account)
  }

  public func personReportSupport() async -> ReportSupport {
    guard let account = await server.account() else { return .unknown }
    return memory.support(.person, account: account)
  }

  public func reportRoom(roomId: String, reason: String) async throws(ReportError) {
    guard let account = await server.account() else { throw .notSignedIn }
    do throws(ReportError) {
      try await server.reportRoom(roomId: roomId, reason: reason)
    } catch {
      remember(error, .room, account: account)
      throw error
    }
  }

  public func reportPerson(userId: String, reason: String) async throws(ReportError) {
    guard let account = await server.account() else { throw .notSignedIn }
    do throws(ReportError) {
      try await server.reportPerson(userId: userId, reason: reason)
    } catch {
      remember(error, .person, account: account)
      throw error
    }
    memory.remember(.supported, .person, account: account)
  }

  public func inviter(roomId: String) async -> ReportedPerson? {
    await server.inviter(roomId: roomId)
  }

  public func remainingSteps(of target: ReportTarget) async -> [ReportFollowUp] {
    guard let account = await server.account() else { return [] }
    return memory.remaining(of: target, account: account)
  }

  public func keepRemaining(_ steps: [ReportFollowUp], of target: ReportTarget) async {
    guard let account = await server.account() else { return }
    memory.keep(steps, of: target, account: account)
  }

  public func keptTargets() async -> [ReportTarget] {
    guard let account = await server.account() else { return [] }
    return memory.keptTargets(account: account)
  }

  private func remember(_ error: ReportError, _ kind: ReportTargetKind, account: String) {
    if error == .unsupported { memory.remember(.unsupported, kind, account: account) }
  }
}

private struct SDKReportServer: ReportServer {
  let client: @Sendable () async -> Client?

  func account() async -> String? {
    try? await client()?.userId()
  }

  func isReportRoomSupported() async throws -> Bool {
    guard let client = await client() else { throw ReportError.notSignedIn }
    return try await client.isReportRoomApiSupported()
  }

  func reportRoom(roomId: String, reason: String) async throws(ReportError) {
    guard let client = await client() else { throw .notSignedIn }
    guard let room = try? client.getRoom(roomId: roomId) else { throw .requestFailed }
    do {
      try await room.reportRoom(reason: reason)
    } catch {
      throw Self.map(error)
    }
  }

  func reportPerson(userId: String, reason: String) async throws(ReportError) {
    guard let client = await client() else { throw .notSignedIn }
    do {
      try await client.reportUser(userId: userId, reason: reason)
    } catch {
      throw Self.map(error)
    }
  }

  func inviter(roomId: String) async -> ReportedPerson? {
    guard let room = try? await client()?.getRoom(roomId: roomId),
      let member = try? await room.inviter()
    else { return nil }
    let name = member.displayName.flatMap { $0.isEmpty ? nil : $0 }
    return ReportedPerson(id: member.userId, name: name ?? member.userId)
  }

  private static func map(_ error: any Error) -> ReportError {
    guard case ClientError.MatrixApi(_, let code, _, _) = error else { return .requestFailed }
    return ReportError(serverCode: code)
  }
}
