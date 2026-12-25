import Domain
import Foundation
import Testing

struct RunningCallKindTests {
  private let now = Date(timeIntervalSince1970: 1_000_000)

  private func member(_ intent: String?, expires: Int = 3_600_000) -> CallMemberEvent {
    let kind = intent.map { #","m.call.intent":"\#($0)""# } ?? ""
    return CallMemberEvent(
      sender: "@bob:b", contentJSON: #"{"device_id":"D","expires":\#(expires)\#(kind)}"#,
      sentAt: now.addingTimeInterval(-60))
  }

  @Test func theMembersSayTheKind() {
    #expect(RunningCallKind.isVoice(members: [member("audio")], now: now) == true)
    #expect(RunningCallKind.isVoice(members: [member("video")], now: now) == false)
    #expect(RunningCallKind.isVoice(members: [member("video"), member("audio")], now: now) == true)
  }

  @Test func aKindThatIsNotSaidIsUnknown() {
    #expect(RunningCallKind.isVoice(members: [], now: now) == nil)
    #expect(RunningCallKind.isVoice(members: [member(nil)], now: now) == nil)
    #expect(RunningCallKind.isVoice(members: [member("video"), member(nil)], now: now) == nil)
  }

  @Test func membersWhoLeftOrExpiredDoNotCount() {
    let left = CallMemberEvent(sender: "@bob:b", contentJSON: "{}", sentAt: now)
    #expect(RunningCallKind.isVoice(members: [left], now: now) == nil)
    #expect(RunningCallKind.isVoice(members: [member("audio", expires: 1000)], now: now) == nil)
  }
}
