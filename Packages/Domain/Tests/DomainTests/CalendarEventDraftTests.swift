import Domain
import Foundation
import Testing

struct CalendarEventDraftTests {
  private let paris = TimeZone(identifier: "Europe/Paris")!
  private let losAngeles = TimeZone(identifier: "America/Los_Angeles")!

  private func draft(
    _ changes: [String: Any?] = [:], roomId: String = "!room:example.org",
    device: TimeZone = .gmt
  ) throws -> CalendarEventDraft {
    var meeting: [String: Any] = [
      "title": "Weekly sync", "start": "2026-03-03T09:00:00Z", "end": "2026-03-03T10:00:00Z",
    ]
    for (key, value) in changes { meeting[key] = value }
    let content: [String: Any] = ["msgtype": "m.text", MeetingCard.contentKey: meeting]
    let json = String(
      decoding: try JSONSerialization.data(withJSONObject: ["content": content]), as: UTF8.self)
    let card = try #require(MeetingCard.read(originalJSON: json))
    return CalendarEventDraft(meeting: card, roomId: roomId, deviceTimeZone: device)
  }

  private func day(_ date: Date, in zone: TimeZone) -> [Int] {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return [parts.year!, parts.month!, parts.day!]
  }

  @Test func aTimedMeetingKeepsItsInstantsAndTimeZone() throws {
    let draft = try draft(["time_zone": "Europe/Paris"], device: losAngeles)
    #expect(draft.title == "Weekly sync")
    #expect(!draft.isAllDay)
    #expect(draft.start == Date(timeIntervalSince1970: 1_772_528_400))
    #expect(draft.end == draft.start.addingTimeInterval(3600))
    #expect(draft.timeZone == paris)
  }

  @Test(arguments: ["Mars/Base", nil])
  func anUnknownTimeZoneFallsBackToTheInstant(name: String?) throws {
    let draft = try draft(["time_zone": name], device: losAngeles)
    #expect(draft.start == Date(timeIntervalSince1970: 1_772_528_400))
    #expect(draft.timeZone == losAngeles)
  }

  @Test(arguments: [
    "Europe/Paris", "America/Los_Angeles", "Pacific/Kiritimati", "Pacific/Pago_Pago",
  ])
  func anAllDayMeetingOfOneDayIsOnThatDayEverywhere(zone: String) throws {
    let device = try #require(TimeZone(identifier: zone))
    let draft = try draft(
      ["start": "2026-03-03", "end": "2026-03-04", "all_day": true], device: device)
    #expect(draft.isAllDay)
    #expect(draft.timeZone == nil)
    #expect(day(draft.start, in: device) == [2026, 3, 3])
    #expect(day(draft.end, in: device) == [2026, 3, 3])
  }

  @Test func anAllDayMeetingOfSeveralDaysEndsOnItsLastDay() throws {
    let draft = try draft(
      ["start": "2026-03-31", "end": "2026-04-03", "all_day": true], device: losAngeles)
    #expect(day(draft.start, in: losAngeles) == [2026, 3, 31])
    #expect(day(draft.end, in: losAngeles) == [2026, 4, 2])
  }

  @Test func theTitleIsCutAndOnOneLine() throws {
    let long = "First\nSecond\u{2028}Third " + String(repeating: "a", count: 500)
    let title = try draft(["title": long]).title
    #expect(title.hasPrefix("First Second Third a"))
    #expect(title.count == 200)
  }

  @Test func theMeetLinkIsTheLinkAndThePlace() throws {
    let draft = try draft(["video_conference_url": "https://meet.example.org/abc"])
    #expect(draft.link?.absoluteString == "https://meet.example.org/abc")
    #expect(draft.location == "https://meet.example.org/abc")
  }

  @Test(arguments: ["javascript:alert(1)", "tel:123", "file:///etc/hosts"])
  func aLinkThatIsNotWebIsLeftOut(link: String) throws {
    let draft = try draft(["video_conference_url": link])
    #expect(draft.link == nil)
    #expect(draft.location == nil)
  }

  @Test func theNotesHoldALinkThatOpensTheRoom() throws {
    let notes = try #require(try draft().notes)
    let link = try #require(notes.split(separator: " ").last.flatMap { URL(string: String($0)) })
    #expect(link.host() == "links.twake.app")
    #expect(
      MatrixLink(url: link)
        == .room(idOrAlias: "!room:example.org", eventId: nil, via: ["example.org"]))
  }

  @Test func aRoomIdWithoutServerStillOpensTheRoom() throws {
    let link = try #require(MatrixLink.appRoom(id: "!a/b+c"))
    #expect(MatrixLink(url: link) == .room(idOrAlias: "!a/b+c", eventId: nil, via: []))
  }
}
