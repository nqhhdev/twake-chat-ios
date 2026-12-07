import Domain
import Foundation

/// A hand-written `RoomListRepository` for tests (ADR 0010: fakes, no mocking library). `start()` answers with the
/// scripted error, or with a stream the test feeds through `send(_:)` and ends through `finish()` or `stop()`.
public final class FakeRoomListRepository: RoomListRepository, @unchecked Sendable {
  private let lock = NSLock()
  private var _startError: RoomListError?
  private var _continuation: AsyncStream<[RoomSummary]>.Continuation?
  private var _startCallCount = 0
  private var _stopCallCount = 0

  public init() {}

  /// When set, `start()` throws it.
  public var startError: RoomListError? {
    get { lock.withLock { _startError } }
    set { lock.withLock { _startError = newValue } }
  }

  public var startCallCount: Int { lock.withLock { _startCallCount } }
  public var stopCallCount: Int { lock.withLock { _stopCallCount } }

  /// True once `start()` returned a stream that has not ended.
  public var isStarted: Bool { lock.withLock { _continuation != nil } }

  /// Publishes a room list on the started stream.
  public func send(_ rooms: [RoomSummary]) {
    _ = lock.withLock { _continuation }?.yield(rooms)
  }

  /// Ends the started stream, as the SDK list ending would.
  public func finish() {
    let continuation = lock.withLock {
      defer { _continuation = nil }
      return _continuation
    }
    continuation?.finish()
  }

  private var _decisions: [String] = []

  /// "accept !id" or "decline !id", in order.
  public var decisions: [String] { lock.withLock { _decisions } }

  public func accept(roomId: String) async throws(RoomListError) {
    lock.withLock { _decisions.append("accept \(roomId)") }
  }

  public func setUnread(_ unread: Bool, roomId: String) async throws(RoomListError) {
    lock.withLock { _decisions.append("\(unread ? "unread" : "read") \(roomId)") }
  }

  public func setFavourite(_ favourite: Bool, roomId: String) async throws(RoomListError) {
    lock.withLock { _decisions.append("\(favourite ? "favourite" : "unfavourite") \(roomId)") }
  }

  public func setLowPriority(_ lowPriority: Bool, roomId: String) async throws(RoomListError) {
    lock.withLock { _decisions.append("\(lowPriority ? "low" : "normal") \(roomId)") }
  }

  public func setMuted(_ muted: Bool, roomId: String) async throws(RoomListError) {
    lock.withLock { _decisions.append("\(muted ? "mute" : "unmute") \(roomId)") }
  }

  public func leave(roomId: String) async throws(RoomListError) {
    lock.withLock { _decisions.append("leave \(roomId)") }
  }

  public func decline(roomId: String) async throws(RoomListError) {
    lock.withLock { _decisions.append("decline \(roomId)") }
  }

  private var _retriedDecryption: [[String]] = []

  public var retriedDecryption: [[String]] { lock.withLock { _retriedDecryption } }

  public func retryDecryption(roomIds: [String]) async {
    lock.withLock { _retriedDecryption.append(roomIds) }
  }

  private var _loadMoreCount = 0
  private var _nameFilters: [String?] = []
  private var _summaries: [String: RoomSummary] = [:]

  public var loadMoreCount: Int { lock.withLock { _loadMoreCount } }
  public var nameFilters: [String?] { lock.withLock { _nameFilters } }

  public func setSummary(_ summary: RoomSummary?, roomId: String) {
    lock.withLock {
      if let summary { _summaries[roomId] = summary } else { _summaries.removeValue(forKey: roomId) }
    }
  }

  public func loadMoreRooms() async {
    lock.withLock { _loadMoreCount += 1 }
  }

  public func setNameFilter(_ query: String?) async {
    lock.withLock { _nameFilters.append(query) }
  }

  public func summary(roomId: String) async -> RoomSummary? {
    lock.withLock { _summaries[roomId] }
  }

  public func start() async throws(RoomListError) -> AsyncStream<[RoomSummary]> {
    let error = lock.withLock {
      _startCallCount += 1
      return _startError
    }
    if let error { throw error }
    finish()
    let (stream, continuation) = AsyncStream<[RoomSummary]>.makeStream()
    lock.withLock { _continuation = continuation }
    return stream
  }

  public func stop() async {
    lock.withLock { _stopCallCount += 1 }
    finish()
  }
}
