import Foundation

public struct RoomMeetingState: Sendable, Equatable {
  public enum Content: Sendable, Equatable {
    case pointer(eventId: String)
    case meeting(MeetingCard)
  }

  public let stateKey: String
  public let content: Content

  public let serverTime: Int64

  public init(stateKey: String, content: Content, serverTime: Int64 = 0) {
    self.stateKey = stateKey
    self.content = content
    self.serverTime = serverTime
  }

  private static let countLimit = 100
  private static let idLimit = 255

  public static func read(events: [Any]) -> [RoomMeetingState] {
    let states = events.compactMap { value -> RoomMeetingState? in
      guard let event = value as? [String: Any],
        event["type"] as? String == MeetingCard.contentKey,
        let stateKey = event["state_key"] as? String, stateKey.utf8.count <= idLimit,
        let content = (event["content"] as? [String: Any]).flatMap(content)
      else { return nil }
      return RoomMeetingState(
        stateKey: stateKey, content: content,
        serverTime: (event["origin_server_ts"] as? NSNumber)?.int64Value ?? 0)
    }
    let newestFirst = states.sorted {
      $0.serverTime == $1.serverTime ? $0.stateKey < $1.stateKey : $0.serverTime > $1.serverTime
    }
    return Array(newestFirst.prefix(countLimit))
  }

  private static func content(_ object: [String: Any]) -> Content? {
    if let eventId = object["event_id"] as? String {
      guard eventId.hasPrefix("$"), eventId.utf8.count <= idLimit else { return nil }
      return .pointer(eventId: eventId)
    }
    let meeting = object[MeetingCard.contentKey] as? [String: Any] ?? object
    return MeetingCard.card(meeting).map(Content.meeting)
  }
}

public struct RoomMeeting: Sendable, Equatable, Identifiable {
  public let stateKey: String
  public let eventId: String?
  public let card: MeetingCard?

  public var id: String { stateKey }

  public init(stateKey: String, eventId: String? = nil, card: MeetingCard?) {
    self.stateKey = stateKey
    self.eventId = eventId
    self.card = card
  }

  public static let previewLimit = 3

  public static func ordered(_ meetings: [RoomMeeting], at now: Date) -> [RoomMeeting] {
    upcoming(meetings, at: now) + unavailable(meetings)
      + meetings.filter { $0.card?.isOver(at: now) == true }
      .sorted { precedes($1, $0) }
  }

  public static func preview(_ meetings: [RoomMeeting], at now: Date) -> [RoomMeeting] {
    Array((upcoming(meetings, at: now) + unavailable(meetings)).prefix(previewLimit))
  }

  private static func upcoming(_ meetings: [RoomMeeting], at now: Date) -> [RoomMeeting] {
    meetings.filter { $0.card?.isOver(at: now) == false }.sorted(by: precedes)
  }

  private static func unavailable(_ meetings: [RoomMeeting]) -> [RoomMeeting] {
    meetings.filter { $0.card == nil }.sorted { $0.stateKey < $1.stateKey }
  }

  private static func precedes(_ first: RoomMeeting, _ second: RoomMeeting) -> Bool {
    let starts = (first.card?.start ?? .distantPast, second.card?.start ?? .distantPast)
    return starts.0 == starts.1 ? first.stateKey < second.stateKey : starts.0 < starts.1
  }
}

public struct RoomMeetingLinks: Sendable, Equatable {
  public let eventIds: Set<String>
  public let uids: Set<String>

  public init(eventIds: Set<String> = [], uids: Set<String> = []) {
    self.eventIds = eventIds
    self.uids = uids
  }

  public init(states: [RoomMeetingState], cards: [String: MeetingCard]) {
    var eventIds: Set<String> = []
    var uids: Set<String> = []
    for state in states {
      switch state.content {
      case .meeting(let card):
        if let uid = card.uid { uids.insert(uid) }
      case .pointer(let eventId):
        eventIds.insert(eventId)
        if let uid = cards[eventId]?.uid { uids.insert(uid) }
      }
    }
    self.init(eventIds: eventIds, uids: uids)
  }

  public func allowsAssociating(_ card: MeetingCard, eventId: String) -> Bool {
    !eventIds.contains(eventId) && card.uid.map(uids.contains) != true
  }
}

public enum RoomMeetingContent {
  private static let keys = [
    "uid", "title", "start", "end", "all_day", "time_zone", "video_conference_url", "url",
    "attendees",
  ]

  public static func state(
    eventId: String, isEncrypted: Bool, originalJSON: String?, latestEditJSON: String?
  ) -> Data? {
    guard
      let meeting = MeetingCard.meeting(
        originalJSON: originalJSON, latestEditJSON: latestEditJSON),
      MeetingCard.card(meeting) != nil
    else { return nil }
    let content: [String: Any] =
      isEncrypted ? ["event_id": eventId] : meeting.filter { keys.contains($0.key) }
    return try? JSONSerialization.data(withJSONObject: content, options: .sortedKeys)
  }
}
