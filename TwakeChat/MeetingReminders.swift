import AppShared
import Domain
import Foundation
@preconcurrency import UserNotifications

protocol MeetingReminderCenter: Sendable {
  func pending() async -> [UNNotificationRequest]
  func add(_ request: UNNotificationRequest) async throws
  func removePending(identifiers: [String]) async
}

struct SystemMeetingReminderCenter: MeetingReminderCenter {
  func pending() async -> [UNNotificationRequest] {
    await UNUserNotificationCenter.current().pendingNotificationRequests()
  }

  func add(_ request: UNNotificationRequest) async throws {
    try await UNUserNotificationCenter.current().add(request)
  }

  func removePending(identifiers: [String]) async {
    UNUserNotificationCenter.current().removePendingNotificationRequests(
      withIdentifiers: identifiers)
  }
}

enum MeetingReminderNotification {
  static let category = "meeting-reminder"
  static let linklessCategory = "meeting-reminder-without-link"
  static let joinAction = "join-meeting"
  static let stateKey = "meeting_state_key"
  static let eventKey = "meeting_event_id"
  static let uidKey = "meeting_uid"
  static let titleKey = "meeting_title"
  static let startKey = "meeting_start"
  static let endKey = "meeting_end"
  static let fireKey = "meeting_fire"
  static let leadKey = "meeting_lead"
  static let linkKey = "meeting_link"
  static let labelKey = "meeting_account_label"

  static func isReminder(category: String) -> Bool {
    category == Self.category || category == linklessCategory
  }

  static var categories: [UNNotificationCategory] {
    let join = UNNotificationAction(
      identifier: joinAction, title: String(localized: "Join"), options: [.foreground])
    return [(category, [join]), (linklessCategory, [])].map { identifier, actions in
      UNNotificationCategory(
        identifier: identifier, actions: actions, intentIdentifiers: [],
        hiddenPreviewsBodyPlaceholder: String(localized: "Meeting reminder"), options: [])
    }
  }

  static func request(_ planned: PlannedMeetingReminder) -> UNNotificationRequest {
    let meeting = planned.meeting
    let content = UNMutableNotificationContent()
    content.title = String(localized: "Meeting in \(planned.lead.rawValue) min: \(meeting.title)")
    content.subtitle = AccountLabel.subtitle(
      meeting.link?.host(percentEncoded: true) ?? "", account: planned.accountLabel)
    content.body = MeetingCard(
      title: meeting.title, schedule: .timed(start: meeting.start, end: meeting.end)
    ).whenText()
    content.sound = .default
    content.threadIdentifier = meeting.roomId
    content.categoryIdentifier = meeting.link == nil ? linklessCategory : category
    var userInfo: [String: Any] = [
      PushPayload.roomIdKey: meeting.roomId, PushPayload.userIdKey: meeting.userId,
      stateKey: meeting.stateKey, titleKey: meeting.title,
      startKey: meeting.start.timeIntervalSinceReferenceDate,
      endKey: meeting.end.timeIntervalSinceReferenceDate,
      fireKey: planned.fireAt.timeIntervalSinceReferenceDate, leadKey: planned.lead.rawValue,
    ]
    userInfo[eventKey] = meeting.eventId
    userInfo[uidKey] = meeting.uid
    userInfo[linkKey] = meeting.link?.absoluteString
    userInfo[labelKey] = planned.accountLabel
    content.userInfo = userInfo
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    var components = calendar.dateComponents(
      [.year, .month, .day, .hour, .minute, .second], from: planned.fireAt)
    components.calendar = calendar
    components.timeZone = .gmt
    return UNNotificationRequest(
      identifier: planned.identifier, content: content,
      trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false))
  }

  static func planned(_ request: UNNotificationRequest) -> PlannedMeetingReminder? {
    let info = request.content.userInfo
    func date(_ key: String) -> Date? {
      (info[key] as? Double).map(Date.init(timeIntervalSinceReferenceDate:))
    }
    guard let userId = PushPayload.userId(in: info), let roomId = PushPayload.roomId(in: info),
      let state = info[stateKey] as? String, let title = info[titleKey] as? String,
      let start = date(startKey), let end = date(endKey), let fireAt = date(fireKey),
      let lead = (info[leadKey] as? Int).flatMap(MeetingReminderLead.init(rawValue:))
    else { return nil }
    let meeting = MeetingReminder(
      userId: userId, roomId: roomId, stateKey: state, eventId: info[eventKey] as? String,
      uid: info[uidKey] as? String, title: title, start: start, end: end,
      link: MeetingCard.webLink(info[linkKey]))
    guard meeting.identifier == request.identifier else { return nil }
    return PlannedMeetingReminder(
      meeting: meeting, lead: lead, fireAt: fireAt, accountLabel: info[labelKey] as? String)
  }
}

struct MeetingReminderSource: Sendable {
  let userId: String
  let repository: any MeetingReminderRepository
  var isDoNotDisturbOn: @Sendable () async -> Bool? = { false }
  var schedule: @Sendable () async throws -> NotificationSchedule? = { nil }

  static func quietHours(
    userId: String, capabilities: any ServerCapabilitiesRepository,
    repository: any NotificationScheduleRepository
  ) -> @Sendable () async throws -> NotificationSchedule? {
    return {
      guard let known = await capabilities.known() else {
        throw NotificationScheduleError.requestFailed
      }
      guard known.twakeChat.quietHoursEnabled else { return nil }
      return try await repository.readSchedule(for: userId)
    }
  }
}

@MainActor
final class MeetingReminders: MeetingReminderSettings {
  static let leadDefaultsKey = "app.twake.ios.chat.meetingReminderLead"
  private static let silencedKey = "app.twake.ios.chat.meetingReminderDoNotDisturb."
  private static let scheduleKey = "app.twake.ios.chat.meetingReminderQuietHours."

  private let center: any MeetingReminderCenter
  private let defaults: UserDefaults
  private let accounts: @MainActor () -> AccountList?
  private let now: @Sendable () -> Date
  private var source: MeetingReminderSource?
  private var snapshots: [MeetingReminderRoom: MeetingReminderSnapshot] = [:]
  private var updated: Set<MeetingReminderRoom> = []
  private var mutedRooms: Set<MeetingReminderRoom> = []
  private var work: Task<Void, Never>?

  init(
    center: any MeetingReminderCenter = SystemMeetingReminderCenter(),
    defaults: UserDefaults = .standard, accounts: @escaping @MainActor () -> AccountList?,
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.center = center
    self.defaults = defaults
    self.accounts = accounts
    self.now = now
  }

  var lead: MeetingReminderLead {
    (defaults.object(forKey: Self.leadDefaultsKey) as? Int)
      .flatMap(MeetingReminderLead.init(rawValue:)) ?? .standard
  }

  func setLead(_ lead: MeetingReminderLead) async {
    defaults.set(lead.rawValue, forKey: Self.leadDefaultsKey)
    await serialized { await self.sync() }
  }

  func follow(_ source: MeetingReminderSource) async {
    self.source = source
    await refresh()
    for await roomId in await source.repository.meetingUpdates() {
      await read(roomId: roomId, userId: source.userId)
    }
  }

  func read(roomId: String, userId: String) async {
    await serialized {
      self.updated.insert(MeetingReminderRoom(userId: userId, roomId: roomId))
      await self.sync()
    }
  }

  func refresh() async {
    await serialized {
      guard let source = self.source else { return }
      if let isOn = await source.isDoNotDisturbOn() {
        self.defaults.set(isOn, forKey: Self.silencedKey + source.userId)
      }
      do {
        let schedule = try await source.schedule()
        self.defaults.set(
          schedule?.json(keeping: nil), forKey: Self.scheduleKey + source.userId)
      } catch {}
      await self.sync()
    }
  }

  func forget(userId: String) async {
    await serialized {
      if self.source?.userId == userId { self.source = nil }
      self.snapshots = self.snapshots.filter { $0.key.userId != userId }
      self.updated = self.updated.filter { $0.userId != userId }
      self.mutedRooms = self.mutedRooms.filter { $0.userId != userId }
      self.defaults.removeObject(forKey: Self.silencedKey + userId)
      self.defaults.removeObject(forKey: Self.scheduleKey + userId)
      await self.removePending { $0.userId == userId }
    }
  }

  func forget(roomId: String, userId: String) async {
    let room = MeetingReminderRoom(userId: userId, roomId: roomId)
    await serialized {
      self.snapshots[room] = nil
      self.updated.remove(room)
      await self.removePending { $0 == room }
    }
  }

  private func removePending(where matches: (MeetingReminderRoom) -> Bool) async {
    let identifiers = await center.pending().compactMap { request -> String? in
      guard let planned = MeetingReminderNotification.planned(request),
        matches(planned.meeting.room)
      else { return nil }
      return request.identifier
    }
    if !identifiers.isEmpty { await center.removePending(identifiers: identifiers) }
  }

  private func sync() async {
    var pending: [String: PlannedMeetingReminder?] = [:]
    for request in await center.pending()
    where request.identifier.hasPrefix(MeetingReminder.identifierPrefix) {
      pending.updateValue(
        MeetingReminderNotification.planned(request), forKey: request.identifier)
    }
    let list = accounts()
    func isSignedIn(_ userId: String) -> Bool {
      list.map { $0.account(userId: userId) != nil } ?? true
    }
    var held = pending.values.compactMap { $0?.meeting }.filter { isSignedIn($0.userId) }
    if let source {
      let rooms = updated.union(snapshots.keys).union(held.map(\.room))
        .filter { $0.userId == source.userId }
      for room in rooms {
        let state = await source.repository.reminderRoomState(roomId: room.roomId)
        if state.isLeft {
          snapshots[room] = nil
          updated.remove(room)
          held.removeAll { $0.room == room }
          continue
        }
        if state.isMuted { mutedRooms.insert(room) } else { mutedRooms.remove(room) }
        if let meetings = await source.repository.knownRoomMeetings(roomId: room.roomId) {
          snapshots[room] = MeetingReminderSnapshot(
            userId: room.userId, roomId: room.roomId, meetings: meetings)
        }
      }
    }
    let meetings = MeetingReminderScheduler.meetings(
      pending: held, read: snapshots.values.filter { isSignedIn($0.room.userId) })
    var silencedAccounts: Set<String> = []
    var schedules: [String: NotificationSchedule] = [:]
    for userId in Set(meetings.map(\.userId)) {
      if defaults.bool(forKey: Self.silencedKey + userId) { silencedAccounts.insert(userId) }
      schedules[userId] = defaults.data(forKey: Self.scheduleKey + userId)
        .flatMap(NotificationSchedule.init(json:))
    }
    var planned = MeetingReminderScheduler.plan(
      meetings, now: now(),
      rules: MeetingReminderRules(
        lead: lead, mutedRooms: mutedRooms, silencedAccounts: silencedAccounts,
        schedules: schedules),
      pending: pending.values.compactMap { $0 })
    for index in planned.indices {
      let slot = list?.account(userId: planned[index].meeting.userId)?.slot
      planned[index].accountLabel = slot.flatMap { list?.notificationLabel(for: $0) }
    }
    let difference = MeetingReminderScheduler.difference(planned: planned, pending: pending)
    if !difference.remove.isEmpty { await center.removePending(identifiers: difference.remove) }
    for reminder in difference.add {
      try? await center.add(MeetingReminderNotification.request(reminder))
    }
  }

  private func serialized(_ body: @escaping @MainActor () async -> Void) async {
    let previous = work
    let next = Task { @MainActor in
      await previous?.value
      await body()
    }
    work = next
    await next.value
  }
}
