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

public struct OwnDeviceRingRule: Sendable {
  private static let serverClockSkew: TimeInterval = 5
  private static let defaultExpiry: TimeInterval = 4 * 60 * 60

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
        && memberships(in: event.contentJSON).contains { membership in
          guard let device = membership["device_id"] as? String, device != deviceId else {
            return false
          }
          let created = date(milliseconds: membership["created_ts"]) ?? event.sentAt
          let expiry = seconds(milliseconds: membership["expires"]) ?? Self.defaultExpiry
          return created >= earliest && created.addingTimeInterval(expiry) > now
        }
    }
  }

  private func memberships(in contentJSON: String) -> [[String: Any]] {
    guard
      let object = try? JSONSerialization.jsonObject(with: Data(contentJSON.utf8)) as? [String: Any]
    else { return [] }
    return object["memberships"] as? [[String: Any]] ?? [object]
  }

  private func seconds(milliseconds value: Any?) -> TimeInterval? {
    (value as? NSNumber).map { $0.doubleValue / 1000 }
  }

  private func date(milliseconds value: Any?) -> Date? {
    seconds(milliseconds: value).map(Date.init(timeIntervalSince1970:))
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
