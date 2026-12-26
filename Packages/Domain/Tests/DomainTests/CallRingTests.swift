import Foundation
import Testing

@testable import Domain

struct CallRingTests {
  private let now = Date(timeIntervalSince1970: 1_000_000)

  private func ring(expiresIn seconds: TimeInterval, account: String? = "@me:a") -> CallRing {
    CallRing(
      roomId: "!r:a", eventId: "$ring", roomName: "Team", isVoice: true,
      expiresAt: now.addingTimeInterval(seconds), accountUserId: account)
  }

  @Test func aRingRingsUntilItExpires() {
    #expect(ring(expiresIn: 30).isRinging(at: now))
    #expect(ring(expiresIn: -5).isRinging(at: now))
    #expect(ring(expiresIn: -61).isRinging(at: now))
    #expect(!ring(expiresIn: -(CallRing.toleratedClockSkew + 1)).isRinging(at: now))
  }

  @Test func aClockFiveMinutesFastKeepsTheRemainingLifetime() {
    let device = now.addingTimeInterval(CallRing.toleratedClockSkew)
    let start = ContinuousClock.now
    let life = ring(expiresIn: 30).lifetime(at: device, monotonic: start)
    #expect(life?.remaining == 30)
    #expect(life?.isRinging(at: start) == true)
  }

  @Test func aRingSetToExpireTooFarAheadDoesNotRing() {
    #expect(ring(expiresIn: CallRing.maximumRingTime).isRinging(at: now))
    #expect(ring(expiresIn: CallRing.maximumRingTime + 30).isRinging(at: now))
    #expect(!ring(expiresIn: CallRing.maximumRingTime + 121).isRinging(at: now))
  }

  @Test func thePayloadComesBackAsTheSameRing() throws {
    let original = ring(expiresIn: 30)
    let decoded = try #require(CallRing(payload: original.payload))
    #expect(decoded == original)
  }

  @Test func aRingWithoutAccountStaysWithout() throws {
    let original = ring(expiresIn: 30, account: nil)
    #expect(original.payload["user_id"] == nil)
    #expect(try #require(CallRing(payload: original.payload)).accountUserId == nil)
  }

  @Test func aPayloadMissingTheRoomTheEventOrTheExpiryIsNoRing() {
    var payload = ring(expiresIn: 30).payload
    payload.removeValue(forKey: "room_id")
    #expect(CallRing(payload: payload) == nil)
    payload = ring(expiresIn: 30).payload
    payload["rtc_notification_event_id"] = ""
    #expect(CallRing(payload: payload) == nil)
    payload = ring(expiresIn: 30).payload
    payload.removeValue(forKey: "expires_at")
    #expect(CallRing(payload: payload) == nil)
  }

  @Test func theAccountIsAddedToARing() {
    let named = ring(expiresIn: 30, account: nil).with(accountUserId: "@me:a")
    #expect(named.accountUserId == "@me:a")
    #expect(named.eventId == "$ring")
  }
}

struct CallRingSystemRingTests {
  private let now = Date(timeIntervalSince1970: 1_700_000_000)

  private var ring: CallRing {
    CallRing(
      roomId: "!a", eventId: "$ring", roomName: "Team", isVoice: false,
      expiresAt: now.addingTimeInterval(30))
  }

  @Test(arguments: [false, nil] as [Bool?])
  func aRingWithoutCallSupportOnlyAlerts(available: Bool?) {
    #expect(!ring.ringsSystem(callsAvailable: available, at: now))
  }

  @Test(arguments: [true, false, nil] as [Bool?])
  func aLiveRingPassesAFocusFilterWhateverTheCallSupport(available: Bool?) {
    let handling = ring.notificationHandling(callsAvailable: available, at: now)

    #expect(handling.passesFocus)
    #expect(handling.ringsSystem == (available == true))
    #expect(
      !ring.notificationHandling(callsAvailable: available, at: now.addingTimeInterval(3600))
        .passesFocus)
  }

  @Test func aLiveRingWithCallSupportRingsTheSystem() {
    #expect(ring.ringsSystem(callsAvailable: true, at: now))
  }
}
