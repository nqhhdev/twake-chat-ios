import Domain
import Foundation
import Testing

struct MeetingReminderTests {
  private static let me = "@me:example.org"
  private static let now = date("2026-10-01T08:00:00Z")

  private static func date(_ text: String) -> Date {
    (try? Date(text, strategy: .iso8601)) ?? .distantPast
  }

  private static func card(
    start: String = "2026-10-01T10:00:00Z", end: String = "2026-10-01T11:00:00Z",
    attendees: [String?] = [me], uid: String? = nil, zone: String? = nil
  ) -> MeetingCard? {
    var meeting: [String: Any] = [
      "title": "Sync", "start": start, "end": end,
      "attendees": attendees.map { userId -> [String: Any] in
        var entry: [String: Any] = ["name": "Me"]
        entry["user_id"] = userId
        return entry
      },
    ]
    meeting["uid"] = uid
    meeting["time_zone"] = zone
    let event: [String: Any] = ["content": ["msgtype": "m.text", MeetingCard.contentKey: meeting]]
    let data = (try? JSONSerialization.data(withJSONObject: event)) ?? Data()
    return MeetingCard.read(originalJSON: String(decoding: data, as: UTF8.self))
  }

  private static func reminder(
    _ key: String = "k", user: String = me, room: String = "!r", start: String,
    eventId: String? = nil, uid: String? = nil
  ) -> MeetingReminder {
    MeetingReminder(
      userId: user, roomId: room, stateKey: key, eventId: eventId, uid: uid, title: "Sync",
      start: date(start), end: date(start).addingTimeInterval(3600))
  }

  private static func plan(
    _ meetings: [MeetingReminder], lead: MeetingReminderLead = .ten, now: Date = now,
    limit: Int = MeetingReminderScheduler.limit
  ) -> [PlannedMeetingReminder] {
    MeetingReminderScheduler.plan(
      meetings, now: now, rules: MeetingReminderRules(lead: lead), limit: limit)
  }

  private static func snapshot(_ meetings: [RoomMeeting], user: String = me)
    -> MeetingReminderSnapshot
  {
    MeetingReminderSnapshot(userId: user, roomId: "!r", meetings: meetings)
  }

  @Test func onlyATimedMeetingThatNamesTheAccountByItsIdCounts() throws {
    let allDay = try #require(Self.card(start: "2026-10-02", end: "2026-10-03"))
    let others = try #require(Self.card(attendees: ["@ann:example.org"]))
    let unnamed = try #require(Self.card(attendees: [nil]))
    let mine = try #require(Self.card(attendees: ["@ann:example.org", Self.me]))

    let snapshot = Self.snapshot([
      RoomMeeting(stateKey: "a", card: allDay), RoomMeeting(stateKey: "b", card: others),
      RoomMeeting(stateKey: "c", card: unnamed), RoomMeeting(stateKey: "d", card: mine),
      RoomMeeting(stateKey: "e", eventId: "$e", card: nil),
    ])

    #expect(snapshot.reminders.map(\.stateKey) == ["d"])
    #expect(snapshot.unresolved == ["e": "$e"])
  }

  @Test func theReminderFiresTheChosenTimeBeforeAndNeverInThePast() {
    let meeting = Self.reminder(start: "2026-10-01T10:00:00Z")

    #expect(
      Self.plan([meeting], lead: .fifteen).map(\.fireAt) == [Self.date("2026-10-01T09:45:00Z")])
    #expect(Self.plan([meeting], lead: .off).isEmpty)
    #expect(Self.plan([meeting], now: Self.date("2026-10-01T09:55:00Z")).isEmpty)
    #expect(Self.plan([meeting], lead: .five, now: Self.date("2026-10-01T09:54:00Z")).count == 1)
    #expect(Self.plan([meeting], now: Self.date("2026-10-01T12:00:00Z")).isEmpty)
  }

  @Test func theTimeFollowsTheMeetingZoneAcrossTheClockChange() throws {
    let cards = try ["2026-10-24T09:00:00", "2026-10-26T09:00:00"].map {
      try #require(Self.card(start: $0, end: $0, zone: "Europe/Paris"))
    }

    let snapshot = Self.snapshot(
      cards.enumerated().map { RoomMeeting(stateKey: "\($0.offset)", card: $0.element) })

    #expect(
      Self.plan(snapshot.reminders).map(\.fireAt) == [
        Self.date("2026-10-24T06:50:00Z"), Self.date("2026-10-26T07:50:00Z"),
      ])
  }

  @Test func theSoonestAreKeptUpToTheLimit() {
    let meetings = (0..<70).reversed().map {
      Self.reminder("k\($0)", start: "2026-10-02T10:00:00Z").moved(by: $0 * 60)
    }

    let planned = Self.plan(meetings)

    #expect(planned.count == MeetingReminderScheduler.limit)
    #expect(MeetingReminderScheduler.limit < 64)
    #expect(planned.first?.meeting.stateKey == "k0")
    #expect(planned.last?.meeting.stateKey == "k31")
  }

  @Test func oneMeetingInTwoRoomsRemindsOncePerAccount() {
    let meetings = [
      Self.reminder(room: "!a", start: "2026-10-01T10:00:00Z", uid: "u"),
      Self.reminder(room: "!b", start: "2026-10-01T10:00:00Z", uid: "u"),
      Self.reminder(user: "@b:x", room: "!a", start: "2026-10-01T10:00:00Z", uid: "u"),
    ]

    #expect(Self.plan(meetings).map(\.meeting.userId).sorted() == ["@b:x", Self.me])
  }

  @Test func mutedRoomsSilencedAccountsAndQuietHoursGetNothing() {
    let meeting = Self.reminder(start: "2026-10-01T10:00:00Z")
    let other = Self.reminder(user: "@b:x", start: "2026-10-01T10:00:00Z")
    let office = NotificationSchedule(
      enabled: true, timeZone: "UTC", days: [1, 2, 3, 4, 5, 6, 7], start: 11 * 60, end: 18 * 60)

    for rules in [
      MeetingReminderRules(lead: .ten, mutedRooms: [meeting.room]),
      MeetingReminderRules(lead: .ten, silencedAccounts: [Self.me]),
      MeetingReminderRules(lead: .ten, schedules: [Self.me: office]),
    ] {
      let planned = MeetingReminderScheduler.plan([meeting, other], now: Self.now, rules: rules)
      #expect(planned.map(\.meeting.userId) == ["@b:x"])
    }
  }

  @Test func aMovedMeetingIsRescheduledUnderTheSameIdAndARemovedOneDropped() throws {
    let before = Self.plan([Self.reminder(start: "2026-10-01T10:00:00Z")])
    let pending = [before[0].identifier: Optional(before[0]), "meeting-reminder.old": nil]

    let moved = Self.plan([Self.reminder(start: "2026-10-01T15:00:00Z")])
    let change = MeetingReminderScheduler.difference(planned: moved, pending: pending)

    #expect(change.add == moved)
    #expect(moved[0].identifier == before[0].identifier)
    #expect(change.remove == ["meeting-reminder.old"])

    let same = MeetingReminderScheduler.difference(
      planned: before, pending: [before[0].identifier: before[0]])
    #expect(same.add.isEmpty && same.remove.isEmpty)
    let gone = MeetingReminderScheduler.difference(
      planned: [], pending: [before[0].identifier: before[0]])
    #expect(gone.remove == [before[0].identifier])
  }

  @Test func aRoomNotReadOrACardNotReadKeepsWhatWasScheduled() throws {
    let unread = Self.reminder(room: "!other", start: "2026-10-01T10:00:00Z")
    let undecrypted = Self.reminder("p", start: "2026-10-01T10:00:00Z", eventId: "$p")
    let removed = Self.reminder("gone", start: "2026-10-01T10:00:00Z")

    let kept = MeetingReminderScheduler.meetings(
      pending: [unread, undecrypted, removed],
      read: [Self.snapshot([RoomMeeting(stateKey: "p", eventId: "$p", card: nil)])])

    #expect(kept == [unread, undecrypted])
  }

  @Test func theStateOfOneAccountLeavesTheOtherAccountAlone() {
    let theirs = Self.reminder(user: "@b:x", start: "2026-10-01T10:00:00Z")

    let kept = MeetingReminderScheduler.meetings(pending: [theirs], read: [Self.snapshot([])])

    #expect(kept == [theirs])
  }

  @Test func raisingTheLeadTooLateKeepsThePendingReminder() {
    let meeting = Self.reminder(start: "2026-10-01T10:00:00Z")
    let pending = Self.plan([meeting])
    let now = Self.date("2026-10-01T09:48:00Z")
    func plan(_ meeting: MeetingReminder, lead: MeetingReminderLead) -> [PlannedMeetingReminder] {
      MeetingReminderScheduler.plan(
        [meeting], now: now, rules: MeetingReminderRules(lead: lead), pending: pending)
    }

    #expect(plan(meeting, lead: .fifteen) == pending)
    #expect(plan(meeting, lead: .off).isEmpty)
    #expect(plan(Self.reminder(start: "2026-10-01T09:55:00Z"), lead: .fifteen).isEmpty)
  }

  @Test(arguments: [MeetingRead.unavailable, .failed, .undecrypted])
  func onlyAnUnavailableCardRemovesThePendingReminderAfterARelaunch(read: MeetingRead) async {
    let cards = MeetingCards()
    let pending = Self.reminder("p", start: "2026-10-01T10:00:00Z", eventId: "$p")
    await cards.keep(
      [RoomMeetingState(stateKey: "p", content: .pointer(eventId: "$p"))], roomId: "!r")

    _ = await cards.resolve(eventId: "$p", roomId: "!r") { read }

    #expect(await kept(pending, cards) == (read == .unavailable ? [] : [pending]))
  }

  @Test func aRedactionSeenBeforeTheRoomStateStillRemovesTheReminder() async {
    let cards = MeetingCards()
    let pending = Self.reminder("p", start: "2026-10-01T10:00:00Z", eventId: "$p")
    await cards.keep(MeetingRead.unavailable, eventId: "$p", roomId: "!r")
    await cards.keep(
      [RoomMeetingState(stateKey: "p", content: .pointer(eventId: "$p"))], roomId: "!r")

    #expect(await kept(pending, cards).isEmpty)
  }

  private func kept(_ pending: MeetingReminder, _ cards: MeetingCards) async -> [MeetingReminder] {
    let meetings = await cards.knownMeetings(roomId: "!r") ?? []
    return MeetingReminderScheduler.meetings(
      pending: [pending], read: [Self.snapshot(meetings)])
  }

  @Test func theCardsKeptSignalChangesAndForgetARedactedOne() async throws {
    let cards = MeetingCards()
    let card = try #require(Self.card())
    let states = [RoomMeetingState(stateKey: "k", content: .pointer(eventId: "$p"))]
    #expect(await cards.knownStates(roomId: "!r") == nil)

    var updates = await cards.updates().makeAsyncIterator()
    await cards.keep(states, roomId: "!r")
    #expect(await updates.next() == "!r")
    await cards.keep(states, roomId: "!r")
    await cards.keep(card, eventId: "$p", roomId: "!r2")
    #expect(await updates.next() == "!r2")

    await cards.keep(card, eventId: "$p", roomId: "!r")
    #expect(await updates.next() == "!r")
    #expect(await cards.isGone(eventId: "$p", roomId: "!r") == false)

    let redaction = TimelineItem(
      id: "1",
      kind: .message(
        TimelineMessage(
          eventId: "$p", senderId: "@a:x", senderName: "A", isOwn: false, date: Self.now,
          body: .redacted)))
    await cards.note([redaction], roomId: "!r")
    #expect(await updates.next() == "!r")
    #expect(await cards.isGone(eventId: "$p", roomId: "!r"))
    #expect(await cards.knownStates(roomId: "!r") == states)
  }
}

extension MeetingReminder {
  fileprivate func moved(by seconds: Int) -> MeetingReminder {
    MeetingReminder(
      userId: userId, roomId: roomId, stateKey: stateKey, title: title,
      start: start.addingTimeInterval(TimeInterval(seconds)),
      end: end.addingTimeInterval(TimeInterval(seconds)))
  }
}
