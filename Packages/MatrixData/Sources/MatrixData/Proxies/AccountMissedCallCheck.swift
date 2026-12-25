import AppShared
import Domain
import Foundation

public struct AccountMissedCallCheck: MissedCallChecking {
  public static let standardRequestTimeout: TimeInterval = 10

  private let locate: @Sendable (String) -> AccountCallDecliner.SessionLocation?
  private let requestTimeout: TimeInterval

  public init(
    locate: @escaping @Sendable (String) -> AccountCallDecliner.SessionLocation?,
    requestTimeout: TimeInterval = AccountMissedCallCheck.standardRequestTimeout
  ) {
    self.locate = locate
    self.requestTimeout = requestTimeout
  }

  public func missedRingStart(roomId: String, eventId: String, accountSlot: String) async
    -> Date?
  {
    guard let location = locate(accountSlot), let stored = try? location.sessionStore.load() else {
      return nil
    }
    let room = "rooms/\(ClientServerRequest.encode(roomId))"
    let ring = ClientServerRequest.encode(eventId)
    let timeout = requestTimeout
    async let event = Self.json("\(room)/event/\(ring)", as: stored, timeout: timeout)
    async let state = Self.json("\(room)/state", as: stored, timeout: timeout)
    async let relations = Self.json(
      "\(room)/relations/\(ring)/m.reference", version: "v1", as: stored, timeout: timeout)
    async let rules = Self.json("pushrules/", as: stored, timeout: timeout)
    guard let ringEvent = await event as? [String: Any],
      let sender = ringEvent["sender"] as? String, let sentAt = Self.sentAt(ringEvent),
      let members = await state as? [[String: Any]],
      let related = (await relations as? [String: Any])?["chunk"] as? [[String: Any]],
      let pushRules = await rules as? [String: Any]
    else { return nil }
    var own = OwnDeviceRingRule(userId: stored.userId, deviceId: stored.deviceId)
    own.ringSentAt = sentAt
    own.members = members.compactMap(Self.callMember)
    own.declinedBy = related.compactMap { $0["sender"] as? String }
    let isMissed = MissedCallRule.isMissed(
      ringSender: sender, own: own, pushRules: pushRules, roomId: roomId, now: Date())
    return isMissed ? sentAt : nil
  }

  private static func json(
    _ path: String, version: String = "v3", as stored: StoredSession, timeout: TimeInterval
  ) async -> Any? {
    guard
      var request = ClientServerRequest.make(
        homeserver: stored.homeserverURL, accessToken: stored.accessToken, path: path,
        version: version)
    else { return nil }
    request.timeoutInterval = timeout
    guard let (status, data) = await ClientServerRequest.answer(request), status == 200 else {
      return nil
    }
    return try? JSONSerialization.jsonObject(with: data)
  }

  private static func sentAt(_ event: [String: Any]) -> Date? {
    (event["origin_server_ts"] as? NSNumber)
      .map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
  }

  private static func callMember(_ event: [String: Any]) -> CallMemberEvent? {
    guard event["type"] as? String == "org.matrix.msc3401.call.member",
      let sender = event["sender"] as? String, let sentAt = sentAt(event),
      let content = event["content"],
      let body = try? JSONSerialization.data(withJSONObject: content)
    else { return nil }
    return CallMemberEvent(
      sender: sender, contentJSON: String(decoding: body, as: UTF8.self), sentAt: sentAt)
  }
}
