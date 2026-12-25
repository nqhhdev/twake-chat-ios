import Domain
import Foundation
import Testing

struct CallPresentationTests {
  @Test func theDefaultTextSizeKeepsElementCallsOwnScale() {
    #expect(CallTextSize.large.fontScale == 1)
  }

  @Test(
    arguments: zip(
      CallTextSize.allCases,
      [0.85, 0.9, 0.95, 1, 1.1, 1.2, 1.35, 1.5, 1.5, 1.5, 1.5, 1.5]))
  func eachTextSizeHasItsScale(size: CallTextSize, scale: Double) {
    #expect(size.fontScale == scale)
  }

  @Test func aCallSaysNothingAboutTheLobbyUnlessToldTo() {
    #expect(CallPresentation().skipLobby == nil)
    #expect(!CallPresentation().isVoice)
  }

  @Test(arguments: [true, false, nil] as [Bool?])
  func aRingKeepsWhetherItsKindIsKnown(isVoice: Bool?) throws {
    let ring = CallRing(
      roomId: "!r", eventId: "$e", roomName: "Team", isVoice: isVoice == true,
      expiresAt: Date(timeIntervalSince1970: 100), isKindKnown: isVoice != nil)
    let read = try #require(CallRing(payload: ring.payload))
    #expect(read == ring)
    #expect(read.with(accountUserId: "@a:b").isKindKnown == (isVoice != nil))
  }
}
