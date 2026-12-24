import Foundation
import Testing

@testable import Domain

struct IncomingRingStopTests {
  @Test func aWithdrawnInviteStopsTheRing() {
    #expect(
      IncomingRingStop.isStopRing(
        type: "m.rtc.invite", contentJSON: #"{"sticky_key":"slot"}"#, ringEventId: "$ring"))
    #expect(
      IncomingRingStop.isStopRing(
        type: "org.matrix.msc4075.rtc.invite", contentJSON: "{}", ringEventId: "$ring"))
  }

  @Test func aZeroLifetimeNotificationStopsOnlyThatRing() {
    let ended = #"{"lifetime":0,"notification_type":"ring"}"#
    #expect(
      IncomingRingStop.isStopRing(
        type: "org.matrix.msc4075.rtc.notification", contentJSON: ended, ringEventId: "$ring"))
    let related = #"{"lifetime":0,"m.relates_to":{"rel_type":"m.reference","event_id":"$ring"}}"#
    #expect(
      IncomingRingStop.isStopRing(
        type: "m.rtc.notification", contentJSON: related, ringEventId: "$ring"))
    let other = #"{"lifetime":0,"m.relates_to":{"rel_type":"m.reference","event_id":"$other"}}"#
    #expect(
      !IncomingRingStop.isStopRing(
        type: "m.rtc.notification", contentJSON: other, ringEventId: "$ring"))
  }

  @Test func aLiveRingNotificationDoesNotStopTheRing() {
    let live = """
      {"lifetime":90000,"notification_type":"ring","m.mentions":{"room":true},"sender_ts":1}
      """
    #expect(
      !IncomingRingStop.isStopRing(
        type: "m.rtc.notification", contentJSON: live, ringEventId: "$ring"))
    #expect(
      !IncomingRingStop.isStopRing(
        type: "m.call.hangup", contentJSON: "{}", ringEventId: "$ring"))
  }

  @Test func anIdleSnapshotDoesNotEndAndALaterHangupDoes() {
    let idle = IncomingRingStop.apply(sawCall: false, signal: .snapshot(.idle))
    #expect(idle == (sawCall: false, end: nil))
    let live = IncomingRingStop.apply(
      sawCall: false,
      signal: .snapshot(RoomCallState(isActive: true, participants: ["@a:b"])))
    #expect(live == (sawCall: true, end: nil))
    let hungUp = IncomingRingStop.apply(sawCall: true, signal: .update(.idle))
    #expect(hungUp == (sawCall: false, end: .remoteEnded))
    let stopped = IncomingRingStop.apply(sawCall: false, signal: .stopRing)
    #expect(stopped.end == .remoteEnded)
  }

  @Test func ringsEndedElsewhereCarryTheirReason() {
    let answered = IncomingRingStop.apply(sawCall: false, signal: .answeredElsewhere)
    #expect(answered.end == .answeredElsewhere)
    let declined = IncomingRingStop.apply(sawCall: true, signal: .declinedElsewhere)
    #expect(declined.end == .declinedElsewhere)
  }
}
