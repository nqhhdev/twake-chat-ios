import Foundation

public enum PermissionAction: String, CaseIterable, Sendable, Hashable, Identifiable {
  case sendMessages
  case invite
  case kick
  case ban
  case redact
  case roomName
  case roomAvatar
  case roomTopic
  case pin
  case calls

  public var id: Self { self }

  public var defaultLevel: Int64 {
    switch self {
    case .sendMessages, .invite, .calls: RoomRoles.everyoneLevel
    case .kick, .ban, .redact, .pin: RoomRoles.moderatorLevel
    case .roomName, .roomAvatar, .roomTopic: RoomRoles.administratorLevel
    }
  }

  fileprivate var thresholdKey: String? {
    switch self {
    case .invite: "invite"
    case .kick: "kick"
    case .ban: "ban"
    case .redact: "redact"
    case .sendMessages, .roomName, .roomAvatar, .roomTopic, .pin, .calls: nil
    }
  }

  fileprivate var stateEventType: String? {
    switch self {
    case .roomName: "m.room.name"
    case .roomAvatar: "m.room.avatar"
    case .roomTopic: "m.room.topic"
    case .pin: "m.room.pinned_events"
    case .calls: "org.matrix.msc3401.call.member"
    case .sendMessages, .invite, .kick, .ban, .redact: nil
    }
  }
}

public struct RoomRolesChange: Sendable, Equatable {
  public enum Target: Sendable, Hashable {
    case action(PermissionAction)
    case member(String)
  }

  public let target: Target
  public let from: Int64
  public let to: Int64

  public init(target: Target, from: Int64, to: Int64) {
    self.target = target
    self.from = from
    self.to = to
  }
}

public enum RoomRolesProblem: Error, Sendable, Equatable {
  case notAllowed
  case aboveOwnLevel(RoomRolesChange.Target)
  case lastAdministrator
}

public enum RoomRolesError: Error, Sendable, Equatable {
  case unreadable
  case rejected(RoomRolesProblem)
  case refused
  case failed
}

public enum RoomRolesSaveResult: Sendable, Equatable {
  case saved(RoomRoles)
  case changedMeanwhile(RoomRoles, [RoomRolesChange])
}

public struct RoomRoles: Sendable, Equatable {
  public static let everyoneLevel: Int64 = 0
  public static let moderatorLevel: Int64 = 50
  public static let administratorLevel: Int64 = 100
  public static let creatorLevel = Int64.max

  public struct Context: Sendable, Equatable {
    public let ownUserId: String
    public let joined: Set<String>
    public let creators: Set<String>
    public let isEncrypted: Bool
    public let isBroadcastChannel: Bool

    public init(
      ownUserId: String, joined: Set<String>, creators: Set<String> = [], isEncrypted: Bool = false,
      isBroadcastChannel: Bool = false
    ) {
      self.ownUserId = ownUserId
      self.joined = joined
      self.creators = creators
      self.isEncrypted = isEncrypted
      self.isBroadcastChannel = isBroadcastChannel
    }
  }

  public let context: Context
  public private(set) var users: [String: Int64]
  public private(set) var events: [String: Int64]
  private var thresholds: [String: Int64]

  private static let thresholdDefaults: [String: Int64] = [
    "users_default": 0, "events_default": 0, "state_default": 50, "invite": 0, "kick": 50,
    "ban": 50, "redact": 50,
  ]

  public init?(content: [String: Any], context: Context) {
    var thresholds: [String: Int64] = [:]
    for key in Self.thresholdDefaults.keys {
      guard let raw = content[key] else { continue }
      guard let level = Self.number(raw) else { return nil }
      thresholds[key] = level
    }
    guard let users = Self.levels(content["users"]), let events = Self.levels(content["events"])
    else { return nil }
    self.context = context
    self.users = users
    self.events = events
    self.thresholds = thresholds
  }

  private static func levels(_ raw: Any?) -> [String: Int64]? {
    guard let raw else { return [:] }
    guard let object = raw as? [String: Any] else { return nil }
    var levels: [String: Int64] = [:]
    for (key, value) in object {
      guard let level = number(value) else { return nil }
      levels[key] = level
    }
    return levels
  }

  private static func number(_ raw: Any) -> Int64? {
    if let text = raw as? String { return Int64(text.trimmingCharacters(in: .whitespaces)) }
    guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
      return nil
    }
    return Int64(exactly: number.doubleValue)
  }

  private func threshold(_ key: String) -> Int64 {
    thresholds[key] ?? Self.thresholdDefaults[key] ?? 0
  }

  public var usersDefault: Int64 { threshold("users_default") }

  public func level(of userId: String) -> Int64 {
    context.creators.contains(userId) ? Self.creatorLevel : users[userId] ?? usersDefault
  }

  public func level(_ action: PermissionAction) -> Int64 {
    if let key = action.thresholdKey { return threshold(key) }
    if let type = action.stateEventType { return events[type] ?? threshold("state_default") }
    let type = context.isEncrypted ? "m.room.encrypted" : "m.room.message"
    return events[type] ?? threshold("events_default")
  }

  public var reactionLevel: Int64 { events["m.reaction"] ?? threshold("events_default") }

  public var redactionLevel: Int64 { events["m.room.redaction"] ?? threshold("events_default") }

  public func level(_ target: RoomRolesChange.Target) -> Int64 {
    switch target {
    case .action(let action): level(action)
    case .member(let userId): level(of: userId)
    }
  }

  public var ownLevel: Int64 { level(of: context.ownUserId) }

  public var levelToChangeRoles: Int64 {
    events["m.room.power_levels"] ?? threshold("state_default")
  }

  public var canChangeRoles: Bool { ownLevel >= levelToChangeRoles }

  public var offeredActions: [PermissionAction] {
    PermissionAction.allCases.filter { $0 != .sendMessages || !context.isBroadcastChannel }
  }

  public func canChange(_ target: RoomRolesChange.Target) -> Bool {
    guard canChangeRoles else { return false }
    switch target {
    case .action(let action):
      return level(action) <= ownLevel
    case .member(let userId):
      if context.creators.contains(userId) { return false }
      return userId == context.ownUserId || level(of: userId) < ownLevel
    }
  }

  public func problem(with changes: [RoomRolesChange]) -> RoomRolesProblem? {
    guard !changes.isEmpty else { return nil }
    guard canChangeRoles else { return .notAllowed }
    for change in changes where !canChange(change.target) || change.to > ownLevel {
      return .aboveOwnLevel(change.target)
    }
    let after = applying(changes)
    return after.hasRoleManager ? nil : .lastAdministrator
  }

  public var hasRoleManager: Bool {
    context.joined.contains { level(of: $0) >= levelToChangeRoles }
  }

  public func applying(_ changes: [RoomRolesChange]) -> RoomRoles {
    var result = self
    for change in changes {
      switch change.target {
      case .member(let userId):
        result.users[userId] = change.to == usersDefault ? nil : change.to
      case .action(let action):
        if let key = action.thresholdKey {
          result.thresholds[key] = change.to
        } else if let type = action.stateEventType {
          result.events[type] = change.to
        } else {
          result.thresholds["events_default"] = change.to
          for type in Self.messageTypes where result.events[type] != nil {
            result.events[type] = change.to
          }
        }
      }
    }
    return result
  }

  private static let messageTypes = ["m.room.message", "m.room.encrypted"]

  public func rebase(_ changes: [RoomRolesChange]) -> (
    pending: [RoomRolesChange], conflicts: [RoomRolesChange]
  ) {
    var pending: [RoomRolesChange] = []
    var conflicts: [RoomRolesChange] = []
    for change in changes {
      let current = level(change.target)
      if current == change.to { continue }
      if current == change.from {
        pending.append(change)
      } else {
        conflicts.append(RoomRolesChange(target: change.target, from: current, to: change.to))
      }
    }
    return (pending, conflicts)
  }

  public static func patching(
    _ content: [String: Any], with changes: [RoomRolesChange], usersDefault: Int64
  ) -> [String: Any] {
    var content = content
    var users = content["users"] as? [String: Any] ?? [:]
    var events = content["events"] as? [String: Any] ?? [:]
    var changedUsers = false
    var changedEvents = false
    for change in changes {
      switch change.target {
      case .member(let userId):
        users[userId] = change.to == usersDefault ? nil : change.to
        changedUsers = true
      case .action(let action):
        if let key = action.thresholdKey {
          content[key] = change.to
        } else if let type = action.stateEventType {
          events[type] = change.to
          changedEvents = true
        } else {
          content["events_default"] = change.to
          for type in messageTypes where events[type] != nil {
            events[type] = change.to
            changedEvents = true
          }
        }
      }
    }
    if changedUsers { content["users"] = users }
    if changedEvents { content["events"] = events }
    return content
  }
}
