import Foundation
import Testing

@testable import Domain

struct RunningCallWindowTests {
  private let now = Date(timeIntervalSince1970: 10_000)

  private func member(created: Int, expires: Int) -> CallMemberEvent {
    CallMemberEvent(
      sender: "@alice:x",
      contentJSON:
        #"{"device_id":"A","created_ts":\#(created * 1000),"expires":\#(expires * 1000)}"#,
      sentAt: now)
  }

  @Test func theWindowRunsFromTheOldestLiveMembershipToTheLastExpiry() throws {
    let window = try #require(
      RunningCallWindow(
        members: [
          member(created: 1_000, expires: 100), member(created: 9_000, expires: 2_000),
          member(created: 9_500, expires: 1_000),
        ], now: now))

    #expect(window.startedAt == Date(timeIntervalSince1970: 9_000))
    #expect(window.expiresAt == Date(timeIntervalSince1970: 11_000))
    #expect(!window.isExpired(at: now))
  }

  @Test func membershipsThatAllRanOutMakeAnExpiredWindow() throws {
    let window = try #require(
      RunningCallWindow(members: [member(created: 1_000, expires: 100)], now: now))

    #expect(window.isExpired(at: now))
  }

  @Test func noMembershipIsUnknown() {
    let left = CallMemberEvent(sender: "@alice:x", contentJSON: "{}", sentAt: now)

    #expect(RunningCallWindow(members: [left], now: now) == nil)
    #expect(RunningCallWindow(members: [], now: now) == nil)
  }

  @Test func aRingFromBeforeTheCallStartedBelongsToAnOlderCall() {
    func includes(_ offset: TimeInterval) -> Bool {
      RunningCallWindow.includesRing(sentAt: now.addingTimeInterval(offset), startedAt: now)
    }

    #expect(includes(5))
    #expect(includes(-30))
    #expect(!includes(-3_600))
  }

  @Test func aRingOlderThanAMembershipCanLiveIsNotRecent() {
    func isRecent(_ age: TimeInterval) -> Bool {
      RunningCallWindow.isWithinLongestLife(ringSentAt: now.addingTimeInterval(-age), now: now)
    }

    #expect(isRecent(3_600))
    #expect(!isRecent(5 * 3_600))
  }
}
