import Foundation

public struct LeaveSeat: Sendable, Equatable {
  public let isOwn: Bool
  public let isJoined: Bool
  public let powerLevel: Int64

  public init(isOwn: Bool, isJoined: Bool, powerLevel: Int64) {
    self.isOwn = isOwn
    self.isJoined = isJoined
    self.powerLevel = powerLevel
  }
}

public struct LeaveStanding: Sendable, Equatable {
  public static let ownerLevel: Int64 = 100

  public let isDirect: Bool
  public let isAlone: Bool
  public let isLastOwner: Bool
  public let needsInvitation: Bool

  public init(
    isDirect: Bool = false, isAlone: Bool = false, isLastOwner: Bool = false,
    needsInvitation: Bool = false
  ) {
    self.isDirect = isDirect
    self.isAlone = isAlone
    self.isLastOwner = isLastOwner
    self.needsInvitation = needsInvitation
  }

  public static func of(
    seats: [LeaveSeat], joinedCount: Int, canChangeRoles: Bool, isDirect: Bool,
    needsInvitation: Bool
  ) -> LeaveStanding? {
    let joined = seats.filter(\.isJoined)
    guard joined.count >= joinedCount, let own = joined.first(where: \.isOwn) else { return nil }
    let others = joined.filter { !$0.isOwn }
    let needed = min(own.powerLevel, ownerLevel)
    let isLastOwner =
      !isDirect && !others.isEmpty && canChangeRoles
      && !others.contains { $0.powerLevel >= needed }
    return LeaveStanding(
      isDirect: isDirect, isAlone: others.isEmpty, isLastOwner: isLastOwner,
      needsInvitation: needsInvitation)
  }
}

public struct LeaveUnsent: Sendable, Equatable {
  public let messages: Int
  public let changes: Int
  public let lastingChanges: Int
  public let hasVoiceNote: Bool

  public init(
    messages: Int = 0, changes: Int = 0, lastingChanges: Int = 0, hasVoiceNote: Bool = false
  ) {
    self.messages = messages
    self.changes = changes
    self.lastingChanges = lastingChanges
    self.hasVoiceNote = hasVoiceNote
  }
}

public struct LeaveFacts: Sendable, Equatable {
  public let name: String
  public let standing: LeaveStanding?
  public let unsent: LeaveUnsent?
  public let scheduled: Int?

  public init(name: String, standing: LeaveStanding?, unsent: LeaveUnsent?, scheduled: Int?) {
    self.name = name
    self.standing = standing
    self.unsent = unsent
    self.scheduled = scheduled
  }

  var isComplete: Bool { standing != nil && unsent != nil && scheduled != nil }
}

public struct LeaveWarning: Sendable, Equatable {
  public let lines: [String]
  public let canChooseOwner: Bool

  public var message: String { lines.joined(separator: "\n") }

  public init(_ rooms: [LeaveFacts]) {
    var lines = [localized("You will no longer receive its messages.")]
    let single = rooms.count == 1 ? rooms.first : nil
    if let single {
      lines += Self.standingLines(single)
    } else {
      lines += Self.summaryLines(rooms)
    }
    let messages = rooms.reduce(0) { $0 + ($1.unsent?.messages ?? 0) }
    if messages > 0 { lines.append(localized("\(messages) unsent messages will not be sent.")) }
    let changes = rooms.reduce(0) { $0 + ($1.unsent?.changes ?? 0) }
    if changes > 0 { lines.append(localized("\(changes) unsent changes will not be sent.")) }
    if rooms.contains(where: { ($0.unsent?.lastingChanges ?? 0) > 0 }) {
      lines.append(localized("Some changes may still be sent if you come back."))
    }
    if rooms.contains(where: { $0.unsent?.hasVoiceNote == true }) {
      lines.append(localized("Your recorded voice message will be deleted."))
    }
    let scheduled = rooms.reduce(0) { $0 + ($1.scheduled ?? 0) }
    if scheduled > 0 {
      lines.append(localized("\(scheduled) scheduled messages will be cancelled."))
    }
    if let single {
      if single.standing == nil {
        lines.append(localized("Could not check who else can manage this chat."))
      }
      if single.unsent == nil || single.scheduled == nil {
        lines.append(localized("Could not check for unsent messages."))
      }
    } else {
      let unchecked = rooms.count { !$0.isComplete }
      if unchecked > 0 {
        lines.append(localized("\(unchecked) chats could not be fully checked."))
      }
    }
    self.lines = lines
    canChooseOwner = single?.standing?.isLastOwner == true
  }

  private static func standingLines(_ room: LeaveFacts) -> [String] {
    guard let standing = room.standing else { return [] }
    var lines: [String] = []
    if standing.isAlone {
      lines.append(localized("You are the only one here."))
    } else if standing.isLastOwner {
      lines.append(
        localized(
          "You are the only owner. Once you leave, nobody else can manage roles."
        ))
    }
    if standing.needsInvitation {
      lines.append(
        standing.isDirect && !standing.isAlone
          ? localized("To come back, the other person has to invite you.")
          : localized("You cannot come back without an invitation."))
    }
    return lines
  }

  private static func summaryLines(_ rooms: [LeaveFacts]) -> [String] {
    var lines: [String] = []
    let owned = rooms.filter { $0.standing?.isLastOwner == true }.map(\.name)
    if !owned.isEmpty {
      lines.append(localized("You are the only owner of \(owned.formatted(.list(type: .and)))."))
    }
    let alone = rooms.filter { $0.standing?.isAlone == true }.map(\.name)
    if !alone.isEmpty {
      lines.append(localized("You are the only one in \(alone.formatted(.list(type: .and)))."))
    }
    let closed = rooms.count { $0.standing?.needsInvitation == true }
    if closed > 0 {
      lines.append(localized("\(closed) of these chats need an invitation to come back."))
    }
    return lines
  }
}
