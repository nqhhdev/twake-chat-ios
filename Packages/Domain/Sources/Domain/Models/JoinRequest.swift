import Foundation

public struct JoinRequest: Sendable, Equatable, Identifiable {
  public let id: String
  public let userId: String
  public let displayName: String?
  public let avatar: MediaReference?
  public let reason: String?
  public let timestamp: Date?
  public let isSeen: Bool

  public init(
    id: String, userId: String, displayName: String?, avatar: MediaReference?, reason: String?,
    timestamp: Date?, isSeen: Bool
  ) {
    self.id = id
    self.userId = userId
    self.displayName = displayName
    self.avatar = avatar
    self.reason = reason
    self.timestamp = timestamp
    self.isSeen = isSeen
  }

  public var name: String { displayName.flatMap { $0.isEmpty ? nil : $0 } ?? userId }
}

public enum KnockRequestsError: Error, Sendable, Equatable {
  case requestFailed
}

public protocol KnockRequestsRepository: Sendable {
  func requests(roomId: String) async -> AsyncStream<[JoinRequest]>
  func canReview(roomId: String) async -> Bool
  func accept(id: String, roomId: String) async throws(KnockRequestsError)
  func decline(id: String, roomId: String) async throws(KnockRequestsError)
  func declineAndBan(id: String, roomId: String) async throws(KnockRequestsError)
  func markSeen(roomId: String) async
}
