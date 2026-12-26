import Foundation

public struct CallMemberEvent: Sendable, Equatable {
  public let sender: String
  public let contentJSON: String
  public let sentAt: Date

  public init(sender: String, contentJSON: String, sentAt: Date) {
    self.sender = sender
    self.contentJSON = contentJSON
    self.sentAt = sentAt
  }
}

private enum CallMembershipContent {
  static let defaultExpiry: TimeInterval = 4 * 60 * 60

  static func memberships(in contentJSON: String) -> [[String: Any]] {
    guard
      let object = try? JSONSerialization.jsonObject(with: Data(contentJSON.utf8)) as? [String: Any]
    else { return [] }
    return object["memberships"] as? [[String: Any]] ?? [object]
  }

  static func created(_ membership: [String: Any], sentAt: Date) -> Date {
    seconds(membership["created_ts"]).map(Date.init(timeIntervalSince1970:)) ?? sentAt
  }

  static func expiry(_ membership: [String: Any]) -> TimeInterval {
    seconds(membership["expires"]) ?? defaultExpiry
  }

  private static func seconds(_ milliseconds: Any?) -> TimeInterval? {
    (milliseconds as? NSNumber).map { $0.doubleValue / 1000 }
  }
}

public enum RunningCallKind {
  public static func isVoice(members: [CallMemberEvent], now: Date) -> Bool? {
    let intents = members.flatMap { event in
      CallMembershipContent.memberships(in: event.contentJSON)
        .filter { membership in
          membership["device_id"] is String
            && CallMembershipContent.created(membership, sentAt: event.sentAt)
              .addingTimeInterval(CallMembershipContent.expiry(membership)) > now
        }
        .map { $0["m.call.intent"] as? String }
    }
    if intents.contains("audio") { return true }
    return !intents.isEmpty && intents.allSatisfy { $0 == "video" } ? false : nil
  }
}

public struct RunningCallWindow: Sendable, Equatable {
  private static let ringSlack: TimeInterval = 60

  public let startedAt: Date
  public let expiresAt: Date

  public init(startedAt: Date, expiresAt: Date) {
    self.startedAt = startedAt
    self.expiresAt = expiresAt
  }

  public init?(members: [CallMemberEvent], now: Date) {
    let spans = members.flatMap { event in
      CallMembershipContent.memberships(in: event.contentJSON)
        .filter { $0["device_id"] is String }
        .map { membership in
          let created = CallMembershipContent.created(membership, sentAt: event.sentAt)
          return (created, created.addingTimeInterval(CallMembershipContent.expiry(membership)))
        }
    }
    guard let latest = spans.map(\.1).max() else { return nil }
    let running = spans.filter { $0.1 > now }
    self.init(startedAt: running.map(\.0).min() ?? latest, expiresAt: latest)
  }

  public func isExpired(at now: Date) -> Bool { expiresAt <= now }

  public static func includesRing(sentAt: Date, startedAt: Date) -> Bool {
    sentAt >= startedAt.addingTimeInterval(-ringSlack)
  }

  public static func isWithinLongestLife(ringSentAt: Date, now: Date) -> Bool {
    ringSentAt >= now.addingTimeInterval(-CallMembershipContent.defaultExpiry)
  }
}

public struct OwnDeviceRingRule: Sendable {
  private static let serverClockSkew: TimeInterval = 5

  public let userId: String
  public let deviceId: String
  public var ringSentAt: Date?
  public var declinedBy: [String] = []
  public var members: [CallMemberEvent] = []

  public init(userId: String, deviceId: String) {
    self.userId = userId
    self.deviceId = deviceId
  }

  public func signal(now: Date) -> IncomingRingSignal? {
    if answered(now: now) { return .answeredElsewhere }
    return declinedBy.contains(userId) ? .declinedElsewhere : nil
  }

  private func answered(now: Date) -> Bool {
    guard let ringSentAt else { return false }
    let earliest = ringSentAt.addingTimeInterval(-Self.serverClockSkew)
    return members.contains { event in
      event.sender == userId
        && CallMembershipContent.memberships(in: event.contentJSON).contains { membership in
          guard let device = membership["device_id"] as? String, device != deviceId else {
            return false
          }
          let created = CallMembershipContent.created(membership, sentAt: event.sentAt)
          let expiry = CallMembershipContent.expiry(membership)
          return created >= earliest && created.addingTimeInterval(expiry) > now
        }
    }
  }
}

public enum OutgoingRing {
  private static let notificationTypes: Set<String> = [
    "m.rtc.notification", "org.matrix.msc4075.rtc.notification",
  ]

  public static func eventId(inDriverMessage message: String) -> String? {
    guard
      let object = try? JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: Any],
      object["api"] as? String == "fromWidget", object["action"] as? String == "send_event",
      let data = object["data"] as? [String: Any], let type = data["type"] as? String,
      notificationTypes.contains(type), let response = object["response"] as? [String: Any]
    else { return nil }
    return response["event_id"] as? String
  }

  public static func isDeclined(
    by decliners: [String], ownUserId: String, memberCount: Int, participants: [String]
  ) -> Bool {
    guard memberCount == 2 else { return false }
    return decliners.contains { $0 != ownUserId && !participants.contains($0) }
  }
}
