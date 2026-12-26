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

  public var people: [String] {
    var seen = Set<String>()
    return participants.filter { seen.insert($0).inserted }
  }

  public static func isLive(hasRoomCall: Bool, isOwnCall: Bool) -> Bool {
    hasRoomCall || isOwnCall
  }
}

public struct CallParticipant: Sendable, Equatable, Identifiable {
  public let id: String
  public let displayName: String?
  public let avatar: MediaReference?
  public let isResolved: Bool

  public init(
    id: String, displayName: String? = nil, avatar: MediaReference? = nil, isResolved: Bool = true
  ) {
    self.isResolved = isResolved
    self.id = id
    self.displayName = displayName
    self.avatar = avatar
  }

  public var name: String { displayName.flatMap { $0.isEmpty ? nil : $0 } ?? id }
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
  var widgetId: String? { get }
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
  func isJoined(roomId: String, accountSlot: String) async -> Bool?
}

public protocol RoomCallRepository: Sendable {
  func isAvailable() async -> Bool
  func availability() async -> CallAvailability
  func passiveAvailability() async -> CallAvailability
  func decline(roomId: String, notificationEventId: String) async
  func callStates(roomId: String) async -> AsyncStream<RoomCallState>
  func runningCallIsVoice(roomId: String) async -> Bool?
  func runningCallWindow(roomId: String) async -> RunningCallWindow?
  func participants(roomId: String, userIds: [String]) async -> [CallParticipant]
  func incomingRingSignals(roomId: String, ringEventId: String) async -> IncomingRingWatch
  func open(roomId: String, intent: CallIntent, presentation: CallPresentation)
    async throws(RoomCallError) -> any CallWidgetSession
}
