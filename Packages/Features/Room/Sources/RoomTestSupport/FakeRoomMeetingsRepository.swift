import Domain
import Foundation

public final class FakeRoomMeetingsRepository: RoomMeetingsRepository, @unchecked Sendable {
  private let lock = NSLock()
  private var _states: [RoomMeetingState]? = []
  private var _canManage = false
  private var _cards: [String: MeetingCard] = [:]
  private var _followers: [String: AsyncStream<MeetingRead>.Continuation] = [:]
  private var _associated: [String] = []
  private var _removed: [String] = []
  private var _writeError: RoomMeetingsError?
  private var _requests: [String] = []
  private var _server: [String: MeetingRead] = [:]

  public init() {}

  public var states: [RoomMeetingState]? {
    get { lock.withLock { _states } }
    set { lock.withLock { _states = newValue } }
  }

  public var canManage: Bool {
    get { lock.withLock { _canManage } }
    set { lock.withLock { _canManage = newValue } }
  }

  public var writeError: RoomMeetingsError? {
    get { lock.withLock { _writeError } }
    set { lock.withLock { _writeError = newValue } }
  }

  public var requests: [String] { lock.withLock { _requests } }
  public var server: [String: MeetingRead] {
    get { lock.withLock { _server } }
    set { lock.withLock { _server = newValue } }
  }

  public var associated: [String] { lock.withLock { _associated } }
  public var removed: [String] { lock.withLock { _removed } }
  public var followed: Set<String> { lock.withLock { Set(_followers.keys) } }

  public func publish(_ card: MeetingCard?, for eventId: String) {
    let follower = lock.withLock {
      _cards[eventId] = card
      return _followers[eventId]
    }
    if let card { follower?.yield(.card(card)) }
  }

  public func yield(_ read: MeetingRead, for eventId: String) {
    lock.withLock { _followers[eventId] }?.yield(read)
  }

  public func meetingStates(roomId: String) async -> [RoomMeetingState]? {
    lock.withLock { _requests.append("states") }
    return states
  }

  public func knownMeetingStates(roomId: String) async -> [RoomMeetingState] { states ?? [] }

  public func knownMeetingCard(eventId: String, roomId: String) async -> MeetingCard? {
    lock.withLock { _cards[eventId] }
  }

  public func followMeeting(eventId: String, roomId: String) async -> AsyncStream<MeetingRead> {
    let (reads, continuation) = AsyncStream<MeetingRead>.makeStream()
    let first = lock.withLock {
      _followers[eventId] = continuation
      return read(eventId)
    }
    continuation.yield(first)
    return reads
  }

  public func readMeeting(eventId: String, roomId: String) async -> MeetingRead {
    lock.withLock {
      _requests.append(eventId)
      return read(eventId)
    }
  }

  private func read(_ eventId: String) -> MeetingRead {
    if let card = _cards[eventId] { return .card(card) }
    return _server[eventId] ?? .undecrypted
  }

  public func rereadMeetingCard(eventId: String, roomId: String) async -> MeetingRead {
    lock.withLock {
      _requests.append("reread \(eventId)")
      let read = _server[eventId] ?? .failed
      switch read {
      case .card(let card): _cards[eventId] = card
      case .unavailable: _cards[eventId] = nil
      case .undecrypted, .failed: break
      }
      return read
    }
  }

  public func canManageMeetings(roomId: String) async -> Bool { canManage }

  public func associateMeeting(eventId: String, roomId: String) async throws(RoomMeetingsError) {
    if let writeError { throw writeError }
    lock.withLock { _associated.append(eventId) }
  }

  public func removeMeeting(stateKey: String, roomId: String) async throws(RoomMeetingsError) {
    if let writeError { throw writeError }
    lock.withLock { _removed.append(stateKey) }
  }
}
