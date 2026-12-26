import Foundation

public enum RoomListPage {
  public static let size = 200
}

public enum RoomStay: Sendable, Equatable {
  case invited
  case joined
  case gone
}

public enum RoomListScope: Sendable, Equatable {
  case named(String)
  case unread
  case favourites
}

/// What the chat list needs from the data layer: the signed-in user's joined rooms, kept up to date. Implemented in
/// MatrixData; no SDK type appears here (ADR 0006).
public protocol RoomListRepository: LeaveCheckRepository {
  /// Starts sync and returns the joined rooms, ordered as the server's room list orders them (most recent activity
  /// first). The stream yields the whole list again each time it changes, and finishes when `stop()` is called. A
  /// second `start()` finishes the stream of the first.
  func start() async throws(RoomListError) -> AsyncStream<[RoomSummary]>

  func typing() async -> AsyncStream<[String: [String]]>

  func followTyping(in roomIds: Set<String>) async

  /// Joins a room the user is invited to.
  func accept(roomId: String) async throws(RoomListError)

  /// Declines an invitation; the room leaves the list.
  func decline(roomId: String) async throws(RoomListError)

  /// Marks the room as unread (`true`), or as read up to its latest message (`false`).
  func setUnread(_ unread: Bool, roomId: String) async throws(RoomListError)

  /// Adds the room to the favourites, or takes it out.
  func setFavourite(_ favourite: Bool, roomId: String) async throws(RoomListError)

  /// Puts the room in low priority (`m.lowpriority` tag), or takes it out.
  func setLowPriority(_ lowPriority: Bool, roomId: String) async throws(RoomListError)

  /// Mutes the room, or goes back to the account's default notifications.
  func setMuted(_ muted: Bool, roomId: String) async throws(RoomListError)

  /// Leaves a joined room; it leaves the list.
  func leave(roomId: String) async throws(RoomListError)

  /// Stops the updates and sync. Does nothing when not started.
  func stop() async

  func retryDecryption(roomIds: [String]) async

  func loadMore() async

  func rooms(matching scope: RoomListScope) async -> AsyncStream<[RoomSummary]>

  func summary(roomId: String) async -> RoomSummary?

  func stay(roomId: String) async -> RoomStay?
}

extension RoomListRepository {
  public func typing() async -> AsyncStream<[String: [String]]> {
    AsyncStream { $0.finish() }
  }

  public func followTyping(in roomIds: Set<String>) async {}

  /// Repositories that keep no tags cannot set low priority.
  public func setLowPriority(_ lowPriority: Bool, roomId: String) async throws(RoomListError) {
    throw .requestFailed
  }

  public func retryDecryption(roomIds: [String]) async {}

  public func loadMore() async {}

  public func rooms(matching scope: RoomListScope) async -> AsyncStream<[RoomSummary]> {
    AsyncStream { $0.finish() }
  }

  public func summary(roomId: String) async -> RoomSummary? { nil }

  public func stay(roomId: String) async -> RoomStay? { nil }
}
