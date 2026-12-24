import Domain
import Foundation
import Room
import RoomTestSupport
import Testing

@testable import TwakeChat

@MainActor
struct VoIPPushTests {
  private let provider = FakeCallProvider()
  private let delegate = AppDelegate()

  init() {
    delegate.callSystem = CallKitReporter(provider: provider, clock: TestClock())
  }

  @Test func anUnusablePayloadStillReportsACallAndEndsIt() async throws {
    await delegate.receive(nil)
    let id = try #require(provider.incomingIds.first)
    #expect(provider.actions == [.incoming(id, nil), .ended(id, .failed)])
  }

  @Test func aRingThatIsOverIsReportedAndEnded() async throws {
    await delegate.receive(
      CallRing(
        roomId: "!a", eventId: "$ring", roomName: "Team", isVoice: false,
        expiresAt: Date().addingTimeInterval(-600)))
    let id = try #require(provider.incomingIds.first)
    #expect(provider.endReasons(of: id) == [.remoteEnded])
  }
}
