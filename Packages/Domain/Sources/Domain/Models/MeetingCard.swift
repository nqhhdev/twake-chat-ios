import Foundation

public struct MeetingCard: Sendable, Equatable {
  public struct Attendee: Sendable, Equatable {
    public let userId: String?
    public let name: String

    public init(userId: String?, name: String) {
      self.userId = userId
      self.name = name
    }
  }

  public enum Schedule: Sendable, Equatable {
    case timed(start: Date, end: Date)
    case allDay(firstDay: Date, lastDay: Date)
  }

  public let uid: String?
  public let title: String
  public let schedule: Schedule
  public let timeZone: TimeZone?
  public let joinLink: URL?
  public let calendarLink: URL?
  public let attendees: [Attendee]

  public init(
    title: String, schedule: Schedule, joinLink: URL? = nil, calendarLink: URL? = nil,
    attendees: [Attendee] = [], uid: String? = nil, timeZone: TimeZone? = nil
  ) {
    self.uid = uid
    self.title = title
    self.schedule = schedule
    self.timeZone = timeZone
    self.joinLink = joinLink
    self.calendarLink = calendarLink
    self.attendees = attendees
  }

  public func isOver(at now: Date) -> Bool {
    switch schedule {
    case .timed(_, let end): end <= now
    case .allDay(_, let lastDay): lastDay.addingTimeInterval(Self.day) <= now
    }
  }

  public var start: Date {
    switch schedule {
    case .timed(let start, _): start
    case .allDay(let firstDay, _): firstDay
    }
  }

  public var participantsText: String? {
    attendees.isEmpty ? nil : localized("\(attendees.count) participants")
  }

  public func whenText(
    timeZone: TimeZone = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent
  ) -> String {
    switch schedule {
    case .timed(let start, let end):
      let calendar = Self.calendar(timeZone)
      let zone = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone)
        .timeZone(.specificName(.short))
      let single = Date.FormatStyle(
        date: .abbreviated, time: .shortened, locale: locale, calendar: calendar,
        timeZone: timeZone)
      let range = Date.IntervalFormatStyle(
        date: .abbreviated, time: .shortened, locale: locale, calendar: calendar,
        timeZone: timeZone)
      let when = start < end ? range.format(start..<end) : single.format(start)
      return "\(when) (\(zone.format(start)))"
    case .allDay(let firstDay, let lastDay):
      let calendar = Self.calendar(.gmt)
      let first = firstDay.addingTimeInterval(Self.halfDay)
      guard firstDay < lastDay else {
        return Date.FormatStyle(
          date: .complete, time: .omitted, locale: locale, calendar: calendar, timeZone: .gmt
        ).format(first)
      }
      return Date.IntervalFormatStyle(
        date: .abbreviated, time: .omitted, locale: locale, calendar: calendar, timeZone: .gmt
      ).format(first..<lastDay.addingTimeInterval(Self.halfDay))
    }
  }

  public func dayTile(
    timeZone: TimeZone = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent
  ) -> (month: String, day: String) {
    let date: Date
    let zone: TimeZone
    switch schedule {
    case .timed(let start, _): (date, zone) = (start, timeZone)
    case .allDay(let firstDay, _): (date, zone) = (firstDay.addingTimeInterval(Self.halfDay), .gmt)
    }
    let style = Date.FormatStyle(locale: locale, calendar: Self.calendar(zone), timeZone: zone)
    return (style.month(.abbreviated).format(date), style.day().format(date))
  }

  public func summary(
    timeZone: TimeZone = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent
  ) -> String {
    [title, whenText(timeZone: timeZone, locale: locale), participantsText]
      .compactMap { $0 }.joined(separator: ", ")
  }

  private static let halfDay: TimeInterval = 12 * 60 * 60
  private static let day: TimeInterval = 24 * 60 * 60

  static func calendar(_ timeZone: TimeZone) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    return calendar
  }
}
