import Domain
import Foundation
import Testing

struct MissedCallRuleTests {
  private let now = Date(timeIntervalSince1970: 1_000_000)
  private let roomId = "!room:x"

  private func own(declinedBy: [String] = [], answeredOn device: String? = nil)
    -> OwnDeviceRingRule
  {
    var own = OwnDeviceRingRule(userId: "@me:x", deviceId: "PHONE")
    own.ringSentAt = now.addingTimeInterval(-30)
    own.declinedBy = declinedBy
    if let device {
      own.members = [
        CallMemberEvent(
          sender: "@me:x", contentJSON: #"{"device_id":"\#(device)"}"#,
          sentAt: now.addingTimeInterval(-10))
      ]
    }
    return own
  }

  private func isMissed(
    sender: String = "@caller:x", own: OwnDeviceRingRule? = nil, override: [String: Any]? = nil,
    room: [String: Any]? = nil
  ) -> Bool {
    let rules: [String: Any] = [
      "global": ["override": override.map { [$0] } ?? [], "room": room.map { [$0] } ?? []]
    ]
    return MissedCallRule.isMissed(
      ringSender: sender, own: own ?? self.own(), pushRules: rules, roomId: roomId, now: now)
  }

  @Test func aRingNobodyTookIsMissed() {
    #expect(isMissed())
    #expect(isMissed(own: own(declinedBy: ["@caller:x"])))
  }

  @Test func theirOwnCallIsNotMissed() {
    #expect(!isMissed(sender: "@me:x"))
  }

  @Test func answeredOrDeclinedElsewhereIsNotMissed() {
    #expect(!isMissed(own: own(answeredOn: "LAPTOP")))
    #expect(!isMissed(own: own(declinedBy: ["@me:x"])))
  }

  @Test(arguments: [(-10.0, false), (-60.0, true)])
  func aMembershipLeftSinceTheRingMeansItWasTaken(sentAt: TimeInterval, missed: Bool) {
    var left = own()
    left.members = [
      CallMemberEvent(sender: "@me:x", contentJSON: "{}", sentAt: now.addingTimeInterval(sentAt))
    ]
    #expect(isMissed(own: left) == missed)
  }

  @Test func aMutedRoomHasNoMissedCall() {
    #expect(!isMissed(override: ["rule_id": roomId, "enabled": true, "actions": [Any]()]))
    #expect(!isMissed(override: ["rule_id": roomId, "actions": ["dont_notify"]]))
    #expect(!isMissed(override: ["rule_id": ".m.rule.master", "enabled": true]))
  }

  @Test func otherRulesKeepTheMissedCall() {
    #expect(isMissed(override: ["rule_id": ".m.rule.master", "enabled": false]))
    #expect(isMissed(override: ["rule_id": "!other:x", "actions": [Any]()]))
    #expect(isMissed(override: ["rule_id": roomId, "actions": ["notify"]]))
    #expect(isMissed(room: ["rule_id": roomId, "actions": [Any]()]))
  }
}
