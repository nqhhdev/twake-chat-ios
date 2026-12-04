import Domain
import Foundation
import MatrixRustSDK

struct KnockNotice: Sendable, Equatable {
  var eventId: String
  var userId: String
  var displayName: String?
  var avatarURL: String?
  var reason: String?
  var timestamp: UInt64?
  var isSeen: Bool
}

protocol KnockSubscription: Sendable {
  func cancel()
}

protocol KnockFeed: Sendable {
  func subscribe(onChange: @escaping @Sendable ([KnockNotice]) -> Void) async throws
    -> any KnockSubscription
  func allowsInvite() async -> Bool
  func accept(id: String) async throws
  func decline(id: String) async throws
  func declineAndBan(id: String) async throws
  func markSeen() async
}

public actor KnockRequestsProxy: KnockRequestsRepository {
  private let connect: @Sendable (String) async -> (any KnockFeed)?
  private var feeds: [String: any KnockFeed] = [:]
  private var streams: [String: AsyncStream<[JoinRequest]>.Continuation] = [:]

  public init(authentication: MatrixAuthenticationRepository) {
    connect = { roomId in
      guard let client = await authentication.clientProxy?.client,
        let room = try? client.getRoom(roomId: roomId)
      else { return nil }
      return SDKKnockFeed(room)
    }
  }

  init(connect: @escaping @Sendable (String) async -> (any KnockFeed)?) {
    self.connect = connect
  }

  public func requests(roomId: String) async -> AsyncStream<[JoinRequest]> {
    let (stream, continuation) = AsyncStream<[JoinRequest]>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    guard let feed = await connect(roomId) else {
      continuation.finish()
      return stream
    }
    feeds[roomId] = feed
    streams[roomId] = continuation
    do {
      let subscription = try await feed.subscribe { [weak self] notices in
        Task { await self?.publish(roomId, notices) }
      }
      continuation.onTermination = { _ in subscription.cancel() }
    } catch {
      feeds[roomId] = nil
      streams[roomId] = nil
      continuation.finish()
    }
    return stream
  }

  public func canReview(roomId: String) async -> Bool {
    if let feed = feeds[roomId] { return await feed.allowsInvite() }
    guard let feed = await connect(roomId) else { return false }
    feeds[roomId] = feed
    return await feed.allowsInvite()
  }

  public func accept(id: String, roomId: String) async throws(KnockRequestsError) {
    try await perform(roomId) { try await $0.accept(id: id) }
  }

  public func decline(id: String, roomId: String) async throws(KnockRequestsError) {
    try await perform(roomId) { try await $0.decline(id: id) }
  }

  public func declineAndBan(id: String, roomId: String) async throws(KnockRequestsError) {
    try await perform(roomId) { try await $0.declineAndBan(id: id) }
  }

  public func markSeen(roomId: String) async {
    await feeds[roomId]?.markSeen()
  }

  private func perform(
    _ roomId: String, _ call: (any KnockFeed) async throws -> Void
  ) async throws(KnockRequestsError) {
    guard let feed = feeds[roomId] else { throw .requestFailed }
    do { try await call(feed) } catch { throw .requestFailed }
  }

  private func publish(_ roomId: String, _ notices: [KnockNotice]) {
    streams[roomId]?.yield(notices.map(Self.joinRequest))
  }

  static func joinRequest(_ notice: KnockNotice) -> JoinRequest {
    JoinRequest(
      id: notice.eventId, userId: notice.userId,
      displayName: notice.displayName.flatMap { $0.isEmpty ? nil : $0 },
      avatar: RoomSummaryMapper.avatar(notice.avatarURL),
      reason: notice.reason.flatMap { $0.isEmpty ? nil : $0 },
      timestamp: notice.timestamp.map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) },
      isSeen: notice.isSeen)
  }
}

private final class SDKKnockFeed: KnockFeed, @unchecked Sendable {
  private let room: Room
  private let lock = NSLock()
  private var actions: [String: KnockRequestActions] = [:]
  private var listener: KnockListener?

  init(_ room: Room) { self.room = room }

  func subscribe(onChange: @escaping @Sendable ([KnockNotice]) -> Void) async throws
    -> any KnockSubscription
  {
    let listener = KnockListener { [weak self] requests in
      self?.replace(requests)
      onChange(requests.map(Self.notice))
    }
    lock.withLock { self.listener = listener }
    return HandleKnockSubscription(
      handle: try await room.subscribeToKnockRequests(listener: listener))
  }

  func allowsInvite() async -> Bool {
    let ownUserId = room.ownUserId()
    let powerLevels = try? await room.getPowerLevels()
    return (try? powerLevels?.canUserInvite(userId: ownUserId)) ?? false
  }

  func accept(id: String) async throws { try await action(id).accept() }
  func decline(id: String) async throws { try await action(id).decline(reason: nil) }
  func declineAndBan(id: String) async throws { try await action(id).declineAndBan(reason: nil) }

  func markSeen() async {
    for action in lock.withLock({ Array(actions.values) }) {
      try? await action.markAsSeen()
    }
  }

  private func action(_ id: String) throws -> KnockRequestActions {
    guard let action = lock.withLock({ actions[id] }) else { throw KnockRequestsError.requestFailed }
    return action
  }

  private func replace(_ requests: [KnockRequest]) {
    lock.withLock {
      actions = Dictionary(uniqueKeysWithValues: requests.map { ($0.eventId, $0.actions) })
    }
  }

  private static func notice(_ request: KnockRequest) -> KnockNotice {
    KnockNotice(
      eventId: request.eventId, userId: request.userId, displayName: request.displayName,
      avatarURL: request.avatarUrl, reason: request.reason, timestamp: request.timestamp,
      isSeen: request.isSeen)
  }
}

private struct HandleKnockSubscription: KnockSubscription {
  let handle: TaskHandle
  func cancel() { handle.cancel() }
}

private final class KnockListener: KnockRequestsListener, @unchecked Sendable {
  private let onChange: @Sendable ([KnockRequest]) -> Void

  init(onChange: @escaping @Sendable ([KnockRequest]) -> Void) { self.onChange = onChange }

  func call(joinRequests: [KnockRequest]) { onChange(joinRequests) }
}
