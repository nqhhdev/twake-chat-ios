import Foundation

public struct CalendarEventDraft: Sendable, Equatable, Identifiable {
  public let id: String
  public let title: String
  public let start: Date
  public let end: Date
  public let isAllDay: Bool
  public let timeZone: TimeZone?
  public let link: URL?
  public let notes: String?

  public var location: String? { link?.absoluteString }

  public init(
    meeting: MeetingCard, roomId: String, deviceTimeZone: TimeZone = .autoupdatingCurrent
  ) {
    let roomLink = MatrixLink.appRoom(id: roomId)
    id = [meeting.uid, meeting.title, roomId].compactMap { $0 }.joined(separator: " ")
    title = meeting.title
    link = meeting.joinLink
    notes = roomLink.map { localized("Chat in Twake Chat: \($0.absoluteString)") }
    switch meeting.schedule {
    case .timed(let start, let end):
      (self.start, self.end, isAllDay) = (start, end, false)
      timeZone = meeting.timeZone ?? deviceTimeZone
    case .allDay(let firstDay, let lastDay):
      start = Self.sameDay(as: firstDay, in: deviceTimeZone)
      end = Self.sameDay(as: lastDay, in: deviceTimeZone)
      isAllDay = true
      timeZone = nil
    }
  }

  private static func sameDay(as utcDay: Date, in timeZone: TimeZone) -> Date {
    let day = MeetingCard.calendar(.gmt).dateComponents([.year, .month, .day], from: utcDay)
    return MeetingCard.calendar(timeZone).date(from: day) ?? utcDay
  }
}
