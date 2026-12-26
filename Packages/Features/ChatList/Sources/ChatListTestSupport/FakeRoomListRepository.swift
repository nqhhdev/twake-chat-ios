import Domain
import Foundation

/// A hand-written `RoomListRepository` for tests (ADR 0010: fakes, no mocking library). `start()` answers with the
/// scripted error, or with a stream the test feeds through `send(_:)` and ends through `finish()` or `stop()`.
public final class FakeRoomListRepository: RoomListRepository, @unchecked Sendable {
  private let lock = NSLock()
  private var _startError: RoomListError?
  private var _continuation: AsyncStream<[RoomSummary]>.Continuation?
  private var _typing: AsyncStream<[String: [String]]>.Continuation?
  private var _typingStream: AsyncStream<[String: [String]]>?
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

  public func sendTyping(_ names: [String: [String]]) {
    _ = lock.withLock { _typing }?.yield(names)
  }

  private var _followedTyping: [Set<String>] = []

  public var followedTyping: [Set<String>] { lock.withLock { _followedTyping } }

  public func followTyping(in roomIds: Set<String>) async {
    lock.withLock { _followedTyping.append(roomIds) }
  }

  public func typing() async -> AsyncStream<[String: [String]]> {
    lock.withLock { _typingStream } ?? AsyncStream { $0.finish() }
  }

  /// Ends the started stream, as the SDK list ending would.
  public func finish() {
    let (continuation, typing) = lock.withLock {
      defer {
        _continuation = nil
        _typing = nil
        _typingStream = nil
      }
      return (_continuation, _typing)
    }
    continuation?.finish()
    typing?.finish()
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

  private var _standings: [String: LeaveStanding] = [:]
  private var _unsent: [String: LeaveUnsent] = [:]
  private var _checkedRooms: [String] = []

  public var standings: [String: LeaveStanding] {
    get { lock.withLock { _standings } }
    set { lock.withLock { _standings = newValue } }
  }

  public var unsent: [String: LeaveUnsent] {
    get { lock.withLock { _unsent } }
    set { lock.withLock { _unsent = newValue } }
  }

  public var checkedRooms: [String] { lock.withLock { _checkedRooms } }

  public func leaveStanding(roomId: String) async -> LeaveStanding? {
    lock.withLock { _checkedRooms.append(roomId) }
    await standingGate?()
    return standings[roomId]
  }

  private var _standingGate: (@Sendable () async -> Void)?

  public var standingGate: (@Sendable () async -> Void)? {
    get { lock.withLock { _standingGate } }
    set { lock.withLock { _standingGate = newValue } }
  }

  public func unsentInRooms(_ roomIds: [String]) async -> [String: LeaveUnsent]? { unsent }

  public func scheduledCounts(in roomIds: [String]) async -> [String: Int]? { [:] }

  public func leave(roomId: String) async throws(RoomListError) {
    lock.withLock { _decisions.append("leave \(roomId)") }
  }

  private var _declineFails = false
  private var _stays: [String: RoomStay] = [:]

  public var stays: [String: RoomStay] {
    get { lock.withLock { _stays } }
    set { lock.withLock { _stays = newValue } }
  }

  public func stay(roomId: String) async -> RoomStay? { stays[roomId] }

  public var declineFails: Bool {
    get { lock.withLock { _declineFails } }
    set { lock.withLock { _declineFails = newValue } }
  }

  public func decline(roomId: String) async throws(RoomListError) {
    lock.withLock { _decisions.append("decline \(roomId)") }
    if declineFails { throw .requestFailed }
  }

  private var _retriedDecryption: [[String]] = []

  public var retriedDecryption: [[String]] { lock.withLock { _retriedDecryption } }

  public func retryDecryption(roomIds: [String]) async {
    lock.withLock { _retriedDecryption.append(roomIds) }
  }

  private var _known: [RoomSummary] = []
  private var _nameQueries: [String] = []
  private var _scopes: [RoomListScope] = []
  private var _summaryRequests: [String] = []
  private var _loadMoreCount = 0
  private var _searches: [String: AsyncStream<[RoomSummary]>.Continuation] = [:]

  public var known: [RoomSummary] {
    get { lock.withLock { _known } }
    set { lock.withLock { _known = newValue } }
  }

  public var scopes: [RoomListScope] { lock.withLock { _scopes } }
  public var nameQueries: [String] { lock.withLock { _nameQueries } }
  public var summaryRequests: [String] { lock.withLock { _summaryRequests } }
  public var loadMoreCount: Int { lock.withLock { _loadMoreCount } }

  public func loadMore() async {
    lock.withLock { _loadMoreCount += 1 }
  }

  public func rooms(matching scope: RoomListScope) async -> AsyncStream<[RoomSummary]> {
    let (stream, continuation) = AsyncStream<[RoomSummary]>.makeStream()
    let found = lock.withLock {
      _scopes.append(scope)
      switch scope {
      case .named(let query):
        _nameQueries.append(query)
        _searches[query] = continuation
        return _known.filter { $0.name.localizedCaseInsensitiveContains(query) }
      case .unread:
        return _known.filter(\.isUnread)
      case .favourites:
        return _known.filter(\.isFavourite)
      }
    }
    continuation.yield(found)
    return stream
  }

  public func publish(_ rooms: [RoomSummary], forQuery query: String) {
    _ = lock.withLock { _searches[query] }?.yield(rooms)
  }

  public func summary(roomId: String) async -> RoomSummary? {
    lock.withLock {
      _summaryRequests.append(roomId)
      return _known.first { $0.id == roomId }
    }
  }

  public func start() async throws(RoomListError) -> AsyncStream<[RoomSummary]> {
    let error = lock.withLock {
      _startCallCount += 1
      return _startError
    }
    if let error { throw error }
    finish()
    let (stream, continuation) = AsyncStream<[RoomSummary]>.makeStream()
    let (typingStream, typing) = AsyncStream<[String: [String]]>.makeStream()
    lock.withLock {
      _continuation = continuation
      _typing = typing
      _typingStream = typingStream
    }
    return stream
  }

  public func stop() async {
    lock.withLock { _stopCallCount += 1 }
    finish()
  }
}
