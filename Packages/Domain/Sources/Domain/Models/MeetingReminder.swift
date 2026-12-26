import Foundation

public enum MeetingReminderLead: Int, CaseIterable, Sendable {
  case off = 0
  case five = 5
  case ten = 10
  case fifteen = 15

  public static let standard = MeetingReminderLead.ten
}

@MainActor
public protocol MeetingReminderSettings: AnyObject {
  var lead: MeetingReminderLead { get }
  func setLead(_ lead: MeetingReminderLead) async
}

public struct MeetingReminderRoom: Sendable, Hashable {
  public let userId: String
  public let roomId: String

  public init(userId: String, roomId: String) {
    self.userId = userId
    self.roomId = roomId
  }
}

public struct MeetingReminder: Sendable, Equatable {
  public let userId: String
  public let roomId: String
  public let stateKey: String
  public let eventId: String?
  public let uid: String?
  public let title: String
  public let start: Date
  public let end: Date
  public let link: URL?

  public init(
    userId: String, roomId: String, stateKey: String, eventId: String? = nil, uid: String? = nil,
    title: String, start: Date, end: Date, link: URL? = nil
  ) {
    self.userId = userId
    self.roomId = roomId
    self.stateKey = stateKey
    self.eventId = eventId
    self.uid = uid
    self.title = title
    self.start = start
    self.end = end
    self.link = link
  }

  public static let identifierPrefix = "meeting-reminder."

  public var identifier: String {
    Self.identifierPrefix + [userId, roomId, stateKey].joined(separator: "\u{1f}")
  }

  public var room: MeetingReminderRoom { MeetingReminderRoom(userId: userId, roomId: roomId) }
}

public struct MeetingReminderSnapshot: Sendable, Equatable {
  public let room: MeetingReminderRoom
  public let reminders: [MeetingReminder]
  public let unresolved: [String: String]

  public init(userId: String, roomId: String, meetings: [RoomMeeting]) {
    room = MeetingReminderRoom(userId: userId, roomId: roomId)
    var reminders: [MeetingReminder] = []
    var unresolved: [String: String] = [:]
    for meeting in meetings {
      guard let card = meeting.card else {
        if let eventId = meeting.eventId { unresolved[meeting.stateKey] = eventId }
        continue
      }
      guard case .timed(let start, let end) = card.schedule,
        card.attendees.contains(where: { $0.userId == userId })
      else { continue }
      reminders.append(
        MeetingReminder(
          userId: userId, roomId: roomId, stateKey: meeting.stateKey, eventId: meeting.eventId,
          uid: card.uid, title: card.title, start: start, end: end, link: card.joinLink))
    }
    self.reminders = reminders
    self.unresolved = unresolved
  }
}

public struct PlannedMeetingReminder: Sendable, Equatable {
  public let meeting: MeetingReminder
  public let lead: MeetingReminderLead
  public let fireAt: Date
  public var accountLabel: String?

  public init(
    meeting: MeetingReminder, lead: MeetingReminderLead, fireAt: Date, accountLabel: String? = nil
  ) {
    self.meeting = meeting
    self.lead = lead
    self.fireAt = fireAt
    self.accountLabel = accountLabel
  }

  public var identifier: String { meeting.identifier }
}

public struct MeetingReminderRules: Sendable {
  public var lead: MeetingReminderLead
  public var mutedRooms: Set<MeetingReminderRoom>
  public var silencedAccounts: Set<String>
  public var schedules: [String: NotificationSchedule]

  public init(
    lead: MeetingReminderLead, mutedRooms: Set<MeetingReminderRoom> = [],
    silencedAccounts: Set<String> = [], schedules: [String: NotificationSchedule] = [:]
  ) {
    self.lead = lead
    self.mutedRooms = mutedRooms
    self.silencedAccounts = silencedAccounts
    self.schedules = schedules
  }
}

public enum MeetingReminderScheduler {
  public static let limit = 32

  public static func meetings(
    pending: [MeetingReminder], read snapshots: [MeetingReminderSnapshot]
  ) -> [MeetingReminder] {
    var read: [MeetingReminderRoom: MeetingReminderSnapshot] = [:]
    for snapshot in snapshots { read[snapshot.room] = snapshot }
    let kept = pending.filter { reminder in
      guard let snapshot = read[reminder.room] else { return true }
      return reminder.eventId != nil && snapshot.unresolved[reminder.stateKey] == reminder.eventId
    }
    return kept + snapshots.flatMap(\.reminders)
  }

  public static func plan(
    _ meetings: [MeetingReminder], now: Date, rules: MeetingReminderRules,
    pending: [PlannedMeetingReminder] = [], limit: Int = limit
  ) -> [PlannedMeetingReminder] {
    guard rules.lead != .off else { return [] }
    var scheduled: [String: PlannedMeetingReminder] = [:]
    for reminder in pending { scheduled[reminder.identifier] = reminder }
    let planned = meetings.compactMap { meeting -> PlannedMeetingReminder? in
      var lead = rules.lead
      var fireAt = meeting.start.addingTimeInterval(TimeInterval(-lead.rawValue * 60))
      if fireAt <= now, let old = scheduled[meeting.identifier],
        old.meeting.start == meeting.start, old.fireAt > now
      {
        (lead, fireAt) = (old.lead, old.fireAt)
      }
      guard fireAt > now, meeting.end > now,
        !rules.mutedRooms.contains(meeting.room),
        !rules.silencedAccounts.contains(meeting.userId),
        !isQuiet(rules.schedules[meeting.userId], at: fireAt)
      else { return nil }
      return PlannedMeetingReminder(meeting: meeting, lead: lead, fireAt: fireAt)
    }
    .sorted {
      $0.fireAt == $1.fireAt ? $0.identifier < $1.identifier : $0.fireAt < $1.fireAt
    }
    var identifiers: Set<String> = []
    var events: Set<[String]> = []
    let unique = planned.filter { reminder in
      guard identifiers.insert(reminder.identifier).inserted else { return false }
      guard let uid = reminder.meeting.uid else { return true }
      return events.insert([reminder.meeting.userId, uid]).inserted
    }
    return Array(unique.prefix(limit))
  }

  public static func difference(
    planned: [PlannedMeetingReminder], pending: [String: PlannedMeetingReminder?]
  ) -> (add: [PlannedMeetingReminder], remove: [String]) {
    let wanted = Set(planned.map(\.identifier))
    return (
      planned.filter { pending[$0.identifier] != .some($0) },
      pending.keys.filter { !wanted.contains($0) }.sorted()
    )
  }

  private static func isQuiet(_ schedule: NotificationSchedule?, at date: Date) -> Bool {
    guard let schedule, schedule.enabled else { return false }
    return schedule.isWithinSchedule(at: date) == false
  }
}
