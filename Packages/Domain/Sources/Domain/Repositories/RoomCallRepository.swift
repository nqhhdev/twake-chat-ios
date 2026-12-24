import Foundation

public struct RoomCallState: Sendable, Equatable {
  public let isActive: Bool
  public let participants: [String]

  public init(isActive: Bool, participants: [String]) {
    self.isActive = isActive
    self.participants = participants
  }

  public static let idle = RoomCallState(isActive: false, participants: [])

  public func includes(_ userId: String) -> Bool { participants.contains(userId) }
}

public enum CallIntent: Sendable, Equatable {
  case start
  case join
}

public enum RoomCallError: Error, Sendable, Equatable {
  case unavailable
  case notJoined
  case notAllowed
  case failed
  case notEncrypted
}

public protocol CallWidgetSession: Sendable {
  var url: URL { get }
  var userId: String { get }
  func messagesToWidget() async -> AsyncStream<String>
  func receiveFromWidget(_ message: String) async
  func peerDecline() async -> AsyncStream<Void>
  func end() async
}

extension CallWidgetSession {
  public func peerDecline() async -> AsyncStream<Void> {
    AsyncStream { $0.finish() }
  }
}

public enum CallAvailability: Sendable, Equatable {
  case available
  case unavailable
  case unknown

  public var knownAvailable: Bool? {
    switch self {
    case .available: true
    case .unavailable: false
    case .unknown: nil
    }
  }
}

public protocol CallAvailabilitySource: Sendable {
  func availability(forUserId userId: String) async -> CallAvailability
}

public protocol CallDeclining: Sendable {
  func decline(roomId: String, eventId: String, accountSlot: String) async
  func endedElsewhere(roomId: String, eventId: String, accountSlot: String) async -> Bool
}

public protocol RoomCallRepository: Sendable {
  func isAvailable() async -> Bool
  func availability() async -> CallAvailability
  func decline(roomId: String, notificationEventId: String) async
  func callStates(roomId: String) async -> AsyncStream<RoomCallState>
  func incomingRingSignals(roomId: String, ringEventId: String) async -> IncomingRingWatch
  func open(roomId: String, intent: CallIntent) async throws(RoomCallError)
    -> any CallWidgetSession
}

extension RoomCallRepository {
  public func availability() async -> CallAvailability {
    await isAvailable() ? .available : .unknown
  }
}

extension RoomCallRepository {
  public func decline(roomId: String, notificationEventId: String) async {}

  public func incomingRingSignals(roomId: String, ringEventId: String) async -> IncomingRingWatch {
    _ = ringEventId
    let states = await callStates(roomId: roomId)
    let (stream, continuation) = AsyncStream<IncomingRingSignal>.makeStream()
    let forward = Task {
      var opened = false
      for await state in states {
        continuation.yield(opened ? .update(state) : .snapshot(state))
        opened = true
        if Task.isCancelled { break }
      }
      continuation.finish()
    }
    continuation.onTermination = { _ in forward.cancel() }
    return IncomingRingWatch(signals: stream) {
      continuation.finish()
      forward.cancel()
    }
  }
}
