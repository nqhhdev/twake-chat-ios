import Foundation
import Testing

@testable import Domain

struct RingElsewhereTests {
  private let sent = Date(timeIntervalSince1970: 1_700_000_000)
  private var now: Date { sent.addingTimeInterval(10) }

  private func member(
    device: String = "OTHER", sender: String = "@me:a", after: TimeInterval = 3,
    extra: String = ""
  ) -> CallMemberEvent {
    CallMemberEvent(
      sender: sender,
      contentJSON:
        #"{"application":"m.call","call_id":"","scope":"m.room","device_id":"\#(device)"\#(extra)}"#,
      sentAt: sent.addingTimeInterval(after))
  }

  private func rule(ringSent: Bool = true) -> OwnDeviceRingRule {
    var rule = OwnDeviceRingRule(userId: "@me:a", deviceId: "THIS")
    if ringSent { rule.ringSentAt = sent }
    return rule
  }

  private func signal(members: [CallMemberEvent]) -> IncomingRingSignal? {
    var rule = rule()
    rule.members = members
    return rule.signal(now: now)
  }

  @Test func joiningOnAnotherOwnDeviceAnswersTheRing() {
    #expect(signal(members: [member()]) == .answeredElsewhere)
  }

  @Test func theLegacyListOfMembershipsAlsoAnswers() {
    let legacy = CallMemberEvent(
      sender: "@me:a",
      contentJSON:
        #"{"memberships":[{"application":"m.call","call_id":"","scope":"m.room","device_id":"OTHER","expires":3600000}]}"#,
      sentAt: sent.addingTimeInterval(2))
    #expect(signal(members: [legacy]) == .answeredElsewhere)
  }

  @Test func thisDeviceSomeoneElseOrALeftCallDoNotAnswer() {
    #expect(signal(members: [member(device: "THIS")]) == nil)
    #expect(signal(members: [member(sender: "@bob:b")]) == nil)
    #expect(
      signal(members: [CallMemberEvent(sender: "@me:a", contentJSON: "{}", sentAt: now)]) == nil)
    #expect(signal(members: []) == nil)
  }

  @Test func anOwnMembershipLeftFromAnOlderCallDoesNotAnswer() {
    #expect(signal(members: [member(after: -600)]) == nil)
    let old = Int(sent.addingTimeInterval(-600).timeIntervalSince1970 * 1000)
    #expect(signal(members: [member(after: 3, extra: ",\"created_ts\":\(old)")]) == nil)
  }

  @Test func anExpiredMembershipDoesNotAnswer() {
    #expect(signal(members: [member(extra: #","expires":1000"#)]) == nil)
  }

  @Test func otherServerClocksAreTolerated() {
    #expect(signal(members: [member(after: -2)]) == .answeredElsewhere)
  }

  @Test func membershipsWaitForTheTimeOfTheRing() {
    var rule = rule(ringSent: false)
    rule.members = [member()]
    #expect(rule.signal(now: now) == nil)
    rule.ringSentAt = sent
    #expect(rule.signal(now: now) == .answeredElsewhere)
  }

  @Test func anOwnDeclineIsDeclinedElsewhereAndOthersAreNot() {
    var rule = rule()
    rule.declinedBy = ["@bob:b"]
    #expect(rule.signal(now: now) == nil)
    rule.declinedBy = ["@bob:b", "@me:a"]
    #expect(rule.signal(now: now) == .declinedElsewhere)
  }

  @Test func anOutgoingRingEndsOnlyWhenTheOnePersonDeclines() {
    let declined = { (by: [String], members: Int, inCall: [String]) in
      OutgoingRing.isDeclined(
        by: by, ownUserId: "@me:a", memberCount: members, participants: inCall)
    }
    #expect(declined(["@bob:b"], 2, ["@me:a"]))
    #expect(!declined(["@bob:b"], 3, ["@me:a"]))
    #expect(!declined(["@me:a"], 2, ["@me:a"]))
    #expect(!declined([], 2, ["@me:a"]))
    #expect(!declined(["@bob:b"], 2, ["@me:a", "@bob:b"]))
  }

  @Test func theRingIdIsReadFromTheWidgetDriverAnswer() {
    for type in ["m.rtc.notification", "org.matrix.msc4075.rtc.notification"] {
      let message = """
        {"api":"fromWidget","action":"send_event","requestId":"1",\
        "data":{"type":"\(type)","content":{}},"response":{"room_id":"!r:a","event_id":"$ring"}}
        """
      #expect(OutgoingRing.eventId(inDriverMessage: message) == "$ring")
    }
  }

  @Test func otherWidgetMessagesNameNoRing() {
    let other = [
      #"{"api":"fromWidget","action":"send_event","data":{"type":"m.reaction"},"response":{"event_id":"$x"}}"#,
      #"{"api":"fromWidget","action":"send_event","data":{"type":"m.rtc.notification"}}"#,
      #"{"api":"toWidget","action":"send_event","data":{"type":"m.rtc.notification"},"response":{"event_id":"$x"}}"#,
      "not json",
    ]
    for message in other {
      #expect(OutgoingRing.eventId(inDriverMessage: message) == nil)
    }
  }
}
