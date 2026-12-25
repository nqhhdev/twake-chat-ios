import AppShared
import Domain
import Foundation

public struct AccountMissedCallCheck: MissedCallChecking {
  private static let requestTimeout: TimeInterval = 10

  private let locate: @Sendable (String) -> AccountCallDecliner.SessionLocation?
  private let answer: @Sendable (URLRequest) async -> (Int, Data)?

  public init(locate: @escaping @Sendable (String) -> AccountCallDecliner.SessionLocation?) {
    self.init(locate: locate) { await ClientServerRequest.answer($0) }
  }

  init(
    locate: @escaping @Sendable (String) -> AccountCallDecliner.SessionLocation?,
    answer: @escaping @Sendable (URLRequest) async -> (Int, Data)?
  ) {
    self.locate = locate
    self.answer = answer
  }

  public func missedRingStart(roomId: String, eventId: String, accountSlot: String) async
    -> Date?
  {
    guard let location = locate(accountSlot), let stored = try? location.sessionStore.load() else {
      return nil
    }
    let room = "rooms/\(ClientServerRequest.encode(roomId))"
    let ring = ClientServerRequest.encode(eventId)
    async let event = json("\(room)/event/\(ring)", as: stored)
    async let state = json("\(room)/state", as: stored)
    async let relations = json(
      "\(room)/relations/\(ring)/m.reference", version: "v1", as: stored)
    async let rules = json("pushrules/", as: stored)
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

  private func json(
    _ path: String, version: String = "v3", as stored: StoredSession
  ) async -> Any? {
    guard
      var request = ClientServerRequest.make(
        homeserver: stored.homeserverURL, accessToken: stored.accessToken, path: path,
        version: version)
    else { return nil }
    request.timeoutInterval = Self.requestTimeout
    guard let (status, data) = await answer(request), status == 200 else {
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
