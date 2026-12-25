import Foundation
import Testing

@testable import Domain

private let paris = "Europe/Paris"
private let english = Locale(identifier: "en_GB")

private func date(_ text: String) -> Date {
  try! Date(text, strategy: .iso8601)
}

private func schedule(
  days: Set<Int> = [1], start: Int = 9 * 60, end: Int = 18 * 60, zone: String = paris,
  enabled: Bool = true
) -> NotificationSchedule {
  NotificationSchedule(enabled: enabled, timeZone: zone, days: days, start: start, end: end)
}

struct NotificationScheduleJSONTests {
  @Test func readsTheSharedFormat() {
    let json =
      #"{"enabled":true,"timezone":"Europe/Paris","days":[1,7,0,8,"2",true,2.5],"start":"09:00","end":"18:30"}"#
    #expect(
      NotificationSchedule(json: Data(json.utf8))
        == schedule(days: [1, 7], end: 18 * 60 + 30))
  }

  @Test func writingKeepsUnknownFields() throws {
    let current = Data(#"{"future":{"a":1},"enabled":false,"days":[9]}"#.utf8)
    let written = try #require(schedule(days: [5, 1]).json(keeping: current))
    #expect(
      String(decoding: written, as: UTF8.self)
        == #"{"days":[1,5],"enabled":true,"end":"18:00","future":{"a":1},"start":"09:00","timezone":"Europe\/Paris"}"#
    )
    #expect(NotificationSchedule(json: written) == schedule(days: [1, 5]))
  }

  @Test(arguments: [
    "", "[]", "{}",
    #"{"enabled":1,"timezone":"UTC","days":[],"start":"09:00","end":"18:00"}"#,
    #"{"enabled":true,"timezone":"UTC","days":[],"start":"24:00","end":"18:00"}"#,
    #"{"enabled":true,"timezone":"UTC","days":[],"start":"9:00","end":"18:00"}"#,
    #"{"enabled":true,"timezone":"UTC","days":"1","start":"09:00","end":"18:00"}"#,
  ])
  func damagedContentIsNotASchedule(_ json: String) {
    #expect(NotificationSchedule(json: Data(json.utf8)) == nil)
  }
}

struct NotificationScheduleTimeTests {
  @Test func startIsInsideAndEndIsOutside() {
    let value = schedule()
    #expect(value.isWithinSchedule(at: date("2026-06-01T06:59:00Z")) == false)
    #expect(value.isWithinSchedule(at: date("2026-06-01T07:00:00Z")) == true)
    #expect(value.isWithinSchedule(at: date("2026-06-01T16:00:00Z")) == false)
    #expect(value.isWithinSchedule(at: date("2026-06-02T08:00:00Z")) == false)
  }

  @Test func theNightBelongsToTheDayItStartedOn() {
    let value = schedule(days: [7], start: 22 * 60, end: 6 * 60, zone: "UTC")
    #expect(value.isWithinSchedule(at: date("2026-06-07T23:00:00Z")) == true)
    #expect(value.isWithinSchedule(at: date("2026-06-08T05:59:00Z")) == true)
    #expect(value.isWithinSchedule(at: date("2026-06-08T06:00:00Z")) == false)
    #expect(value.isWithinSchedule(at: date("2026-06-07T05:00:00Z")) == false)
    #expect(value.isWithinSchedule(at: date("2026-06-08T23:00:00Z")) == false)
  }

  @Test func anInvalidZoneIsIgnored() {
    let value = schedule(zone: "Mars/Olympus")
    #expect(value.isWithinSchedule(at: date("2026-06-01T10:00:00Z")) == nil)
    #expect(value.nextEdge(after: date("2026-06-01T10:00:00Z")) == nil)
    #expect(value.statusText(at: date("2026-06-01T10:00:00Z"), locale: english) == nil)
  }

  @Test func aStartSkippedByTheClockBeginsAtTheChange() {
    let value = schedule(days: [7], start: 2 * 60 + 30, end: 4 * 60)
    let before = date("2026-03-29T00:30:00Z")
    #expect(value.isWithinSchedule(at: before) == false)
    #expect(value.nextEdge(after: before) == date("2026-03-29T01:00:00Z"))
  }

  @Test func aRepeatedHourHasEveryEdge() {
    let value = schedule(days: [7], start: 2 * 60 + 15, end: 2 * 60 + 45)
    #expect(value.nextEdge(after: date("2026-10-25T00:00:00Z")) == date("2026-10-25T00:15:00Z"))
    #expect(value.nextEdge(after: date("2026-10-25T00:20:00Z")) == date("2026-10-25T00:45:00Z"))
    #expect(value.nextEdge(after: date("2026-10-25T00:50:00Z")) == date("2026-10-25T01:15:00Z"))
    #expect(value.nextEdge(after: date("2026-10-25T01:20:00Z")) == date("2026-10-25T01:45:00Z"))
  }

  @Test func statusNamesTheTimeInTheScheduleZone() {
    #expect(
      schedule().statusText(at: date("2026-06-01T10:00:00Z"), locale: english)
        == "Notifications pause at 18:00")
    #expect(
      schedule().statusText(at: date("2026-06-01T05:00:00Z"), locale: english)
        == "Notifications resume at 09:00")
    #expect(
      schedule().statusText(at: date("2026-06-05T10:00:00Z"), locale: english)
        == "Notifications resume Monday at 09:00")
    #expect(
      schedule(start: 22 * 60, end: 6 * 60).statusText(
        at: date("2026-06-01T21:00:00Z"), locale: english)
        == "Notifications pause Tuesday at 06:00")
  }

  @Test func statusFollowsTheTwelveHourClock() {
    let text = schedule().statusText(
      at: date("2026-06-01T10:00:00Z"), locale: Locale(identifier: "en_US"))
    #expect(text?.contains("6:00") == true)
    #expect(text?.contains("PM") == true)
  }

  @Test func thereIsNoStatusWithoutAnEdgeOrWhenOff() {
    let now = date("2026-06-01T10:00:00Z")
    #expect(schedule(days: []).statusText(at: now, locale: english) == nil)
    #expect(schedule(enabled: false).statusText(at: now, locale: english) == nil)
    let always = schedule(days: Set(1...7), start: 0, end: 0)
    #expect(always.statusText(at: now, locale: english) == nil)
  }

  @Test func chipsStartOnTheLocaleFirstDay() {
    #expect(NotificationSchedule.weekdays(startingOn: 1) == [7, 1, 2, 3, 4, 5, 6])
    #expect(NotificationSchedule.weekdays(startingOn: 2) == [1, 2, 3, 4, 5, 6, 7])
    #expect(NotificationSchedule.weekdays(startingOn: 7) == [6, 7, 1, 2, 3, 4, 5])
  }
}
