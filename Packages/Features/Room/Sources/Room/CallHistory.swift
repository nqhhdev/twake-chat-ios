import Foundation

public enum CallHistoryOutcome: String, Codable, Sendable, Equatable {
  case outgoing
  case incoming
  case missed
  case declined
}

public struct CallHistoryRecord: Codable, Sendable, Equatable, Identifiable {
  public let id: UUID
  public let roomId: String
  public let title: String
  public let startedAt: Date
  public let endedAt: Date
  public let outcome: CallHistoryOutcome
  public let hasVideo: Bool
  public let eventId: String?

  public init(
    id: UUID, roomId: String, title: String, startedAt: Date, endedAt: Date,
    outcome: CallHistoryOutcome, hasVideo: Bool, eventId: String? = nil
  ) {
    self.id = id
    self.roomId = roomId
    self.title = title
    self.startedAt = startedAt
    self.endedAt = endedAt
    self.outcome = outcome
    self.hasVideo = hasVideo
    self.eventId = eventId
  }
}

public protocol CallHistoryStoring: AnyObject, Sendable {
  func records() -> [CallHistoryRecord]
  func remember(_ record: CallHistoryRecord)
}

public enum CallHistoryList {
  public static let recentLimit = 50

  public static func recent(_ records: [CallHistoryRecord], limit: Int = recentLimit)
    -> [CallHistoryRecord]
  {
    Array(
      records.sorted { lhs, rhs in
        if lhs.endedAt != rhs.endedAt { return lhs.endedAt > rhs.endedAt }
        return lhs.id.uuidString > rhs.id.uuidString
      }.prefix(max(0, limit)))
  }

  public static func remembering(
    _ records: [CallHistoryRecord], _ record: CallHistoryRecord, limit: Int = recentLimit
  ) -> [CallHistoryRecord] {
    recent(records.filter { !same($0, record) } + [record], limit: limit)
  }

  public static func same(_ existing: CallHistoryRecord, _ record: CallHistoryRecord) -> Bool {
    if existing.id == record.id { return true }
    guard let eventId = record.eventId else { return false }
    return existing.eventId == eventId && existing.outcome == record.outcome
  }
}

public struct CallHistoryGroup: Equatable, Sendable, Identifiable {
  public let day: Date
  public let roomId: String
  public let title: String
  public let latest: CallHistoryRecord
  public let count: Int

  public var id: String { "\(day.timeIntervalSince1970)|\(roomId)" }
}

public struct CallHistoryDay: Equatable, Sendable, Identifiable {
  public let day: Date
  public var groups: [CallHistoryGroup]

  public var id: Date { day }
}

public enum CallHistoryGrouping {
  public static func days(
    _ records: [CallHistoryRecord], limit: Int = CallHistoryList.recentLimit,
    calendar: Calendar = .current
  ) -> [CallHistoryDay] {
    var days: [CallHistoryDay] = []
    for group in groups(records, limit: limit, calendar: calendar) {
      if let index = days.lastIndex(where: { calendar.isDate($0.day, inSameDayAs: group.day) }) {
        days[index].groups.append(group)
      } else {
        days.append(CallHistoryDay(day: group.day, groups: [group]))
      }
    }
    return days
  }

  public static func groups(
    _ records: [CallHistoryRecord], limit: Int = CallHistoryList.recentLimit,
    calendar: Calendar = .current
  ) -> [CallHistoryGroup] {
    let listed = CallHistoryList.recent(records, limit: limit)
    var order: [String] = []
    var buckets: [String: (latest: CallHistoryRecord, day: Date, count: Int)] = [:]
    for record in listed {
      let day = calendar.startOfDay(for: record.endedAt)
      let key = "\(day.timeIntervalSince1970)|\(record.roomId)"
      if var existing = buckets[key] {
        existing.count += 1
        buckets[key] = existing
      } else {
        buckets[key] = (record, day, 1)
        order.append(key)
      }
    }
    return order.compactMap { key in
      guard let bucket = buckets[key] else { return nil }
      return CallHistoryGroup(
        day: bucket.day, roomId: bucket.latest.roomId, title: bucket.latest.title,
        latest: bucket.latest, count: bucket.count)
    }
  }
}

enum CallHistoryRowText {
  static func outcome(_ outcome: CallHistoryOutcome) -> String {
    switch outcome {
    case .outgoing: localized("Outgoing")
    case .incoming: localized("Incoming")
    case .missed: localized("Missed")
    case .declined: localized("Declined")
    }
  }

  static func medium(_ record: CallHistoryRecord) -> String {
    record.hasVideo ? localized("Video") : localized("Voice")
  }

  static func symbol(_ outcome: CallHistoryOutcome) -> String {
    switch outcome {
    case .outgoing: "phone.arrow.up.right"
    case .incoming, .missed: "phone.arrow.down.left"
    case .declined: "phone.down"
    }
  }

  static func duration(_ record: CallHistoryRecord) -> String? {
    guard record.outcome == .outgoing || record.outcome == .incoming else { return nil }
    let seconds = record.endedAt.timeIntervalSince(record.startedAt)
    guard seconds >= 1 else { return nil }
    let formatter = DateComponentsFormatter()
    formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : [.minute, .second]
    formatter.unitsStyle = .abbreviated
    formatter.maximumUnitCount = 2
    return formatter.string(from: seconds)
  }

  static func detail(_ record: CallHistoryRecord) -> String {
    let outcome = outcome(record.outcome)
    let medium = medium(record)
    if let duration = duration(record) {
      return "\(outcome) · \(medium) · \(duration)"
    }
    return "\(outcome) · \(medium)"
  }
}

public final class CallHistoryFileStore: CallHistoryStoring, @unchecked Sendable {
  public let fileURL: URL
  private let lock = NSLock()
  private let afterWrite: @Sendable (URL) -> Void

  public init(fileURL: URL, afterWrite: @escaping @Sendable (URL) -> Void = { _ in }) {
    self.fileURL = fileURL
    self.afterWrite = afterWrite
    afterWrite(fileURL)
  }

  public static func standard(
    afterWrite: @escaping @Sendable (URL) -> Void
  ) -> CallHistoryFileStore {
    let root =
      FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    return CallHistoryFileStore(
      fileURL: root.appending(path: "call-history.json"), afterWrite: afterWrite)
  }

  public func records() -> [CallHistoryRecord] {
    lock.lock()
    defer { lock.unlock() }
    return loaded()
  }

  public func remember(_ record: CallHistoryRecord) {
    lock.lock()
    defer { lock.unlock() }
    let next = CallHistoryList.remembering(loaded(), record)
    let folder = fileURL.deletingLastPathComponent()
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    guard let data = try? JSONEncoder().encode(next) else { return }
    try? data.write(to: fileURL, options: .atomic)
    afterWrite(fileURL)
  }

  private func loaded() -> [CallHistoryRecord] {
    guard let data = try? Data(contentsOf: fileURL),
      let decoded = try? JSONDecoder().decode([CallHistoryRecord].self, from: data)
    else { return [] }
    return decoded
  }
}
