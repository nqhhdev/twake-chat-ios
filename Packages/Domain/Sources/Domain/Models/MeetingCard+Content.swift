import Foundation

extension MeetingCard {
  public static let contentKey = "app.twake.chat.meeting"

  static let titleLimit = 200
  static let attendeeLimit = 100
  private static let scalarsPerCharacter = 4
  private static let linkLimit = 2048
  private static let uidLimit = 255
  private static let eventLimit = 131_072

  public static func read(originalJSON: String?, latestEditJSON: String? = nil) -> MeetingCard? {
    meeting(originalJSON: originalJSON, latestEditJSON: latestEditJSON).flatMap(card)
  }

  static func meeting(originalJSON: String?, latestEditJSON: String?) -> [String: Any]? {
    let edited = content(of: latestEditJSON)?["m.new_content"] as? [String: Any]
    guard let content = edited ?? content(of: originalJSON),
      content["msgtype"] as? String == "m.text",
      let meeting = content[contentKey] as? [String: Any]
    else { return nil }
    return meeting
  }

  private static func content(of json: String?) -> [String: Any]? {
    guard let json, json.utf8.count <= eventLimit,
      let event = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
    else { return nil }
    return event["content"] as? [String: Any]
  }

  static func card(_ meeting: [String: Any]) -> MeetingCard? {
    guard isAbsent(meeting["recurrence"]), let title = text(meeting["title"]), !title.isEmpty,
      let schedule = schedule(meeting)
    else { return nil }
    let attendees = (meeting["attendees"] as? [Any] ?? []).prefix(attendeeLimit)
      .compactMap(attendee)
    let calendarLink = webLink(meeting["url"]).flatMap {
      $0.scheme?.lowercased() == "https" ? $0 : nil
    }
    return MeetingCard(
      title: title, schedule: schedule, joinLink: webLink(meeting["video_conference_url"]),
      calendarLink: calendarLink, attendees: attendees, uid: uid(meeting["uid"]),
      timeZone: timeZone(meeting))
  }

  private static func timeZone(_ meeting: [String: Any]) -> TimeZone? {
    (meeting["time_zone"] as? String).flatMap(TimeZone.init(identifier:))
  }

  private static func uid(_ value: Any?) -> String? {
    guard let uid = value as? String, !uid.isEmpty, uid.utf8.count <= uidLimit else { return nil }
    return uid
  }

  private static func isAbsent(_ value: Any?) -> Bool {
    value == nil || value is NSNull
  }

  private static func text(_ value: Any?) -> String? {
    guard let text = value as? String else { return nil }
    let hidden: Set<Unicode.Scalar> = [
      "\u{202A}", "\u{202B}", "\u{202C}", "\u{202D}", "\u{202E}",
      "\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}",
    ]
    var scalars = String.UnicodeScalarView()
    for scalar in text.unicodeScalars.prefix(titleLimit * scalarsPerCharacter * 2)
    where !hidden.contains(scalar) {
      let isBreak = scalar.properties.generalCategory == .control || scalar.properties.isWhitespace
      scalars.append(isBreak ? " " : scalar)
    }
    let line = String(scalars).split(separator: " ").joined(separator: " ")
    let cut = String(line.prefix(titleLimit))
    let capped = cut.unicodeScalars.prefix(titleLimit * scalarsPerCharacter)
    return String(String.UnicodeScalarView(capped))
  }

  private static func attendee(_ value: Any) -> Attendee? {
    guard let entry = value as? [String: Any] else { return nil }
    let userId = (entry["user_id"] as? String).flatMap {
      $0.utf8.count <= 255 && AddressBookEntry.isUserId($0) ? $0 : nil
    }
    return Attendee(userId: userId, name: text(entry["name"]) ?? "")
  }

  public static func webLink(_ value: Any?) -> URL? {
    guard let text = value as? String, text.utf8.count <= linkLimit,
      let url = URL(string: text, encodingInvalidCharacters: false),
      let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
      url.host()?.isEmpty == false, url.user() == nil, url.password() == nil
    else { return nil }
    return url
  }

  private struct Instant {
    let date: Date
    let isDateOnly: Bool
  }

  private static func schedule(_ meeting: [String: Any]) -> Schedule? {
    let zone = timeZone(meeting)
    let allDay: Bool
    if let value = meeting["all_day"], !(value is NSNull) {
      guard let number = value as? NSNumber, isBoolean(number) else { return nil }
      allDay = number.boolValue
    } else {
      allDay = false
    }
    guard let start = instant(meeting["start"], zone: allDay ? zone ?? .gmt : zone),
      let end = instant(meeting["end"], zone: allDay ? zone ?? .gmt : zone),
      start.date <= end.date
    else { return nil }
    if allDay || (start.isDateOnly && end.isDateOnly) {
      return days(start: start.date, end: end.date)
    }
    guard !start.isDateOnly, !end.isDateOnly else { return nil }
    return .timed(start: start.date, end: end.date)
  }

  private static func days(start: Date, end: Date) -> Schedule {
    let utc = calendar(.gmt)
    let first = utc.startOfDay(for: start)
    let last = end > start ? utc.startOfDay(for: end.addingTimeInterval(-0.001)) : first
    return .allDay(firstDay: first, lastDay: max(first, last))
  }

  private static func isBoolean(_ number: NSNumber) -> Bool {
    CFGetTypeID(number) == CFBooleanGetTypeID()
  }

  private static func instant(_ value: Any?, zone: TimeZone?) -> Instant? {
    let pattern =
      /([0-9]{4})-([0-9]{2})-([0-9]{2})(?:T([0-9]{2}):([0-9]{2})(?::([0-9]{2})(\.[0-9]{1,9})?)?(Z|[+-][0-9]{2}:?[0-9]{2})?)?/
    guard let text = value as? String, text.utf8.count <= 40,
      let match = text.wholeMatch(of: pattern)
    else { return nil }
    let (_, year, month, day, hour, minute, second, fraction, offset) = match.output
    let isDateOnly = hour == nil
    let named: TimeZone?
    if isDateOnly {
      named = .gmt
    } else if let offset {
      named = fixedZone(offset)
    } else {
      named = zone
    }
    guard let named else { return nil }
    var components = DateComponents(
      year: Int(year), month: Int(month), day: Int(day), hour: hour.flatMap { Int($0) } ?? 0,
      minute: minute.flatMap { Int($0) } ?? 0, second: second.flatMap { Int($0) } ?? 0)
    guard (1...12).contains(components.month ?? 0), (0...23).contains(components.hour ?? -1),
      (0...59).contains(components.minute ?? -1), (0...60).contains(components.second ?? -1)
    else { return nil }
    let calendar = calendar(named)
    let firstOfMonth = DateComponents(year: components.year, month: components.month, day: 1)
    guard let monthStart = calendar.date(from: firstOfMonth),
      let daysInMonth = calendar.range(of: .day, in: .month, for: monthStart),
      daysInMonth.contains(components.day ?? 0)
    else { return nil }
    components.nanosecond = 0
    guard let date = calendar.date(from: components) else { return nil }
    let extra = fraction.flatMap { Double($0) } ?? 0
    return Instant(date: date.addingTimeInterval(extra), isDateOnly: isDateOnly)
  }

  private static func fixedZone(_ offset: Substring) -> TimeZone? {
    if offset == "Z" { return .gmt }
    let digits = offset.dropFirst().filter { $0 != ":" }
    guard let hours = Int(digits.prefix(2)), let minutes = Int(digits.suffix(2)), hours <= 18,
      minutes <= 59
    else { return nil }
    let seconds = hours * 3600 + minutes * 60
    return TimeZone(secondsFromGMT: offset.hasPrefix("-") ? -seconds : seconds)
  }
}
