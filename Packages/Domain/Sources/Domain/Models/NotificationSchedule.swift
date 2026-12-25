import Foundation

public struct NotificationSchedule: Sendable, Equatable {
  public static let accountDataType = "app.twake.chat.notification_schedule"

  public var enabled: Bool
  public var timeZone: String
  public var days: Set<Int>
  public var start: Int
  public var end: Int

  public init(enabled: Bool, timeZone: String, days: Set<Int>, start: Int, end: Int) {
    self.enabled = enabled
    self.timeZone = timeZone
    self.days = days
    self.start = start
    self.end = end
  }

  public static func proposal(timeZone: String) -> NotificationSchedule {
    NotificationSchedule(
      enabled: false, timeZone: timeZone, days: [1, 2, 3, 4, 5], start: 9 * 60, end: 18 * 60)
  }

  public init?(json: Data) {
    guard let object = Self.object(json),
      let enabled = object["enabled"].flatMap(Self.boolean),
      let timeZone = object["timezone"] as? String,
      let days = object["days"] as? [Any],
      let start = (object["start"] as? String).flatMap(Self.minutes),
      let end = (object["end"] as? String).flatMap(Self.minutes)
    else { return nil }
    self.init(
      enabled: enabled, timeZone: timeZone, days: Set(days.compactMap(Self.day)), start: start,
      end: end)
  }

  public func json(keeping current: Data?) -> Data? {
    var object = current.flatMap(Self.object) ?? [:]
    object["enabled"] = enabled
    object["timezone"] = timeZone
    object["days"] = days.sorted()
    object["start"] = Self.text(start)
    object["end"] = Self.text(end)
    return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
  }

  public func isWithinSchedule(at date: Date) -> Bool? {
    guard let calendar = calendar else { return nil }
    let parts = calendar.dateComponents([.weekday, .hour, .minute], from: date)
    guard let weekday = parts.weekday, let hour = parts.hour, let minute = parts.minute else {
      return nil
    }
    let today = (weekday + 5) % 7 + 1
    let yesterday = (today + 5) % 7 + 1
    let now = hour * 60 + minute
    if start < end { return days.contains(today) && now >= start && now < end }
    return (days.contains(today) && now >= start) || (days.contains(yesterday) && now < end)
  }

  public func nextEdge(after date: Date) -> Date? {
    guard let calendar = calendar, let within = isWithinSchedule(at: date) else { return nil }
    var candidates: [Date] = []
    let today = calendar.startOfDay(for: date)
    for offset in 0...8 {
      guard let day = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
      for minutes in [start, end] {
        for repeated in [Calendar.RepeatedTimePolicy.first, .last] {
          if let candidate = calendar.date(
            bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day,
            matchingPolicy: .nextTime, repeatedTimePolicy: repeated)
          {
            candidates.append(candidate)
          }
        }
      }
    }
    var transition = date
    for _ in 0..<2 {
      guard let next = calendar.timeZone.nextDaylightSavingTimeTransition(after: transition) else {
        break
      }
      candidates.append(next)
      transition = next
    }
    return candidates.sorted().first { $0 > date && isWithinSchedule(at: $0) != within }
  }

  public func statusText(at date: Date, locale: Locale) -> String? {
    guard enabled, let calendar = calendar, let within = isWithinSchedule(at: date),
      let edge = nextEdge(after: date)
    else { return nil }
    var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    let time = edge.formatted(style.hour().minute())
    if calendar.isDate(edge, inSameDayAs: date) {
      return within
        ? localized("Notifications pause at \(time)")
        : localized("Notifications resume at \(time)")
    }
    style = style.weekday(.wide)
    let day = edge.formatted(style)
    return within
      ? localized("Notifications pause \(day) at \(time)")
      : localized("Notifications resume \(day) at \(time)")
  }

  public static func weekdays(startingOn firstWeekday: Int) -> [Int] {
    (0..<7).map { (firstWeekday - 1 + $0 + 6) % 7 + 1 }
  }

  private var calendar: Calendar? {
    guard let zone = TimeZone(identifier: timeZone) else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    return calendar
  }

  private static func object(_ data: Data) -> [String: Any]? {
    try? JSONSerialization.jsonObject(with: data) as? [String: Any]
  }

  private static func boolean(_ value: Any) -> Bool? {
    guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
      return nil
    }
    return number.boolValue
  }

  private static func day(_ value: Any) -> Int? {
    guard boolean(value) == nil, let number = value as? NSNumber,
      let day = Int(exactly: number.doubleValue), (1...7).contains(day)
    else { return nil }
    return day
  }

  private static func minutes(_ text: String) -> Int? {
    let parts = text.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 2,
      parts.allSatisfy({ $0.count == 2 && $0.allSatisfy { "0123456789".contains($0) } }),
      let hour = Int(parts[0]), let minute = Int(parts[1]), hour < 24, minute < 60
    else { return nil }
    return hour * 60 + minute
  }

  private static func text(_ minutes: Int) -> String {
    let hour = minutes / 60
    let minute = minutes % 60
    return "\(hour < 10 ? "0" : "")\(hour):\(minute < 10 ? "0" : "")\(minute)"
  }
}
