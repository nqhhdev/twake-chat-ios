import Foundation
import Testing

@testable import Domain

struct MeetingCardTests {
  private let english = Locale(identifier: "en_US")
  private let paris = TimeZone(identifier: "Europe/Paris")!
  private let hanoi = TimeZone(identifier: "Asia/Ho_Chi_Minh")!

  private static func meeting(_ changes: [String: Any?] = [:]) -> [String: Any] {
    var meeting: [String: Any] = [
      "uid": "1", "title": "Weekly sync", "start": "2026-03-03T09:00:00Z",
      "end": "2026-03-03T10:00:00Z", "all_day": false, "time_zone": "Europe/Paris",
      "video_conference_url": "https://meet.example.org/abc-defg-hij",
      "url": "https://calendar.example.org/e/1",
      "attendees": [["user_id": "@ann:example.org", "name": "Ann"]],
    ]
    for (key, value) in changes { meeting[key] = value }
    return meeting
  }

  private static func event(_ meeting: Any?, msgtype: String = "m.text") -> String {
    var content: [String: Any] = ["msgtype": msgtype, "body": "📅 Weekly sync"]
    content[MeetingCard.contentKey] = meeting
    return json(["type": "m.room.message", "content": content])
  }

  private static func json(_ object: [String: Any]) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
  }

  private func read(_ changes: [String: Any?] = [:]) -> MeetingCard? {
    MeetingCard.read(originalJSON: Self.event(Self.meeting(changes)))
  }

  private func date(_ iso: String) -> Date {
    try! Date(iso, strategy: .iso8601)
  }

  private func timed(_ start: String, _ end: String) -> MeetingCard.Schedule {
    .timed(start: date(start), end: date(end))
  }

  private func days(_ first: String, _ last: String) -> MeetingCard.Schedule {
    .allDay(firstDay: date("\(first)T00:00:00Z"), lastDay: date("\(last)T00:00:00Z"))
  }

  @Test func readsAWellFormedMeeting() {
    let card = read()

    #expect(card?.title == "Weekly sync")
    #expect(card?.schedule == timed("2026-03-03T09:00:00Z", "2026-03-03T10:00:00Z"))
    #expect(card?.joinLink?.absoluteString == "https://meet.example.org/abc-defg-hij")
    #expect(card?.attendees == [.init(userId: "@ann:example.org", name: "Ann")])
  }

  @Test(arguments: [
    "2026-03-03T10:00:00+01:00", "2026-03-03T10:00:00.000+0100", "2026-03-03T09:00Z",
    "2026-03-03T10:00:00",
  ])
  func readsEveryDateTimeForm(start: String) {
    #expect(
      read(["start": start])?.schedule == timed("2026-03-03T09:00:00Z", "2026-03-03T10:00:00Z"))
  }

  @Test func showsThePlainBodyForASeries() {
    let series: [String: Any] = ["rrule": "FREQ=WEEKLY", "exdates": [String](), "overrides": []]

    #expect(read(["recurrence": series]) == nil)
    #expect(read(["recurrence": "FREQ=WEEKLY"]) == nil)
    #expect(read(["recurrence": NSNull()])?.title == "Weekly sync")
  }

  @Test func readsAnHttpsCalendarLinkOnly() {
    #expect(read()?.calendarLink?.absoluteString == "https://calendar.example.org/e/1")
    for link in [
      "http://calendar.example.org/e/1", "https://user@calendar.example.org/e/1",
      "javascript:alert(1)",
    ] {
      let card = read(["url": link])
      #expect(card != nil)
      #expect(card?.calendarLink == nil)
    }
  }

  @Test func readsADateTimeWithoutOffsetAcrossDaylightSaving() {
    let card = read(["start": "2026-03-28T10:00:00", "end": "2026-03-29T10:00:00"])

    #expect(card?.schedule == timed("2026-03-28T09:00:00Z", "2026-03-29T08:00:00Z"))
  }

  @Test func refusesADateTimeWithoutOffsetOrZone() {
    #expect(read(["start": "2026-03-03T09:00:00", "time_zone": "Mars/Base"]) == nil)
    #expect(read(["start": "2026-03-03T09:00:00", "time_zone": nil]) == nil)
  }

  @Test(arguments: [
    "", "tomorrow", "2026-02-30T09:00:00Z", "2026-13-01T09:00:00Z", "2026-03-03T25:00:00Z",
    "2026-03-03T09:00:00+99:00", "2026-03-04T09:00:00Z", "2026-03-03",
  ])
  func refusesABadStart(start: String) {
    #expect(read(["start": start]) == nil)
  }

  @Test func refusesWrongTypes() {
    #expect(read(["start": true]) == nil)
    #expect(read(["start": 1_772_528_400_000]) == nil)
    #expect(read(["end": nil]) == nil)
    #expect(read(["all_day": "yes"]) == nil)
    #expect(read(["all_day": 1]) == nil)
    #expect(read(["title": 7]) == nil)
    #expect(read(["title": "   "]) == nil)
    #expect(read(["title": nil]) == nil)
  }

  @Test func refusesEventsThatAreNotAMeetingText() {
    #expect(MeetingCard.read(originalJSON: nil) == nil)
    #expect(MeetingCard.read(originalJSON: "[1]") == nil)
    #expect(MeetingCard.read(originalJSON: "{") == nil)
    #expect(MeetingCard.read(originalJSON: Self.event(nil)) == nil)
    #expect(MeetingCard.read(originalJSON: Self.event("meeting")) == nil)
    #expect(MeetingCard.read(originalJSON: Self.event(Self.meeting(), msgtype: "m.notice")) == nil)
    let huge = Self.meeting(["uid": String(repeating: "a", count: 200_000)])
    #expect(MeetingCard.read(originalJSON: Self.event(huge)) == nil)
  }

  @Test func limitsLongAndHiddenText() {
    let title = "A\n\u{202E}B\t" + String(repeating: "x", count: 500)
    let card = read(["title": title])

    #expect(card?.title.hasPrefix("A B x") == true)
    #expect(card?.title.count == 200)
    let stacked = "a" + String(repeating: "\u{301}", count: 5000)
    #expect((read(["title": stacked])?.title.unicodeScalars.count ?? 0) <= 800)
  }

  @Test(arguments: [
    "javascript:alert(1)", "file:///etc/passwd", "matrix:u/a:b", "https://", "not a link",
    "https://user:pass@meet.example.org/abc", "https://meet.example.org/a b",
  ])
  func dropsAHostileLinkAndKeepsTheCard(link: String) {
    let card = read(["video_conference_url": link])

    #expect(card != nil)
    #expect(card?.joinLink == nil)
  }

  @Test func keepsAtMostAHundredAttendeesAndNullsInvalidIds() {
    var attendees: [Any] = [["user_id": "ann", "name": "Ann"], "junk", ["name": 3]]
    attendees += (0..<200).map { ["user_id": "@u\($0):example.org", "name": "U"] }

    let card = read(["attendees": attendees])

    #expect(card?.attendees.count == 99)
    #expect(card?.attendees.first == .init(userId: nil, name: "Ann"))
    #expect(card?.attendees[1] == .init(userId: nil, name: ""))
    #expect(read(["attendees": "all"])?.attendees.isEmpty == true)
  }

  @Test func readsAllDayDaysInUTCWithAnExclusiveEnd() {
    let one = read(["all_day": true, "start": "2026-03-03", "end": "2026-03-04"])
    let same = read(["all_day": true, "start": "2026-03-03", "end": "2026-03-03"])
    let several = read([
      "all_day": true, "start": "2026-03-03T00:00:00Z", "end": "2026-03-06T00:00:00Z",
    ])

    #expect(one?.schedule == days("2026-03-03", "2026-03-03"))
    #expect(same?.schedule == days("2026-03-03", "2026-03-03"))
    #expect(several?.schedule == days("2026-03-03", "2026-03-05"))
  }

  @Test func showsAllDayDaysWhateverTheReadersZone() {
    let card = read(["all_day": true, "start": "2026-03-03", "end": "2026-03-04"])!
    let far = TimeZone(identifier: "Pacific/Honolulu")!

    let text = card.whenText(timeZone: far, locale: english)

    #expect(text == card.whenText(timeZone: hanoi, locale: english))
    #expect(text.contains("March 3, 2026"))
    #expect(card.dayTile(timeZone: far, locale: english).day == "3")
  }

  @Test func showsSeveralDays() {
    let card = read(["all_day": true, "start": "2026-03-03", "end": "2026-03-06"])!

    let text = card.whenText(timeZone: paris, locale: english)

    #expect(text.contains("3"))
    #expect(text.contains("5"))
    #expect(!text.contains("6,"))
  }

  @Test func showsTimesInTheReadersZone() {
    let card = read()!

    let there = card.whenText(timeZone: hanoi, locale: english)

    #expect(there.contains("4:00"))
    #expect(there.contains("GMT+7"))
    #expect(card.whenText(timeZone: paris, locale: english).contains("10:00"))
  }

  @Test func summaryNamesTitleDateAndParticipants() {
    let summary = read()!.summary(timeZone: paris, locale: english)

    #expect(summary.hasPrefix("Weekly sync, "))
    #expect(summary.contains("Mar 3, 2026"))
    #expect(summary.contains(", 1 participant"))
    #expect(read(["attendees": []])?.participantsText == nil)
  }

  @Test func followsTheLatestEdit() {
    var content: [String: Any] = ["msgtype": "m.text", "body": "* moved"]
    content["m.new_content"] = [
      "msgtype": "m.text", "body": "moved",
      MeetingCard.contentKey: Self.meeting(["title": "Moved"]),
    ]
    let edit = Self.json(["content": content])
    let removed = Self.json([
      "content": ["m.new_content": ["msgtype": "m.text", "body": "cancelled"]]
    ])
    let original = Self.event(Self.meeting())

    #expect(MeetingCard.read(originalJSON: original, latestEditJSON: edit)?.title == "Moved")
    #expect(MeetingCard.read(originalJSON: original, latestEditJSON: removed) == nil)
    #expect(MeetingCard.read(originalJSON: original, latestEditJSON: "{")?.title == "Weekly sync")
  }
}
