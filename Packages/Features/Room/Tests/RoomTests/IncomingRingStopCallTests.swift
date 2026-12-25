import Domain
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct IncomingRingStopCallTests {
  private let now = Date(timeIntervalSince1970: 1_700_000_000)
  private let start = ContinuousClock.now

  private func ring(eventId: String) -> CallRing {
    CallRing(
      roomId: "!r:a", eventId: eventId, roomName: "Team", isVoice: false,
      expiresAt: now.addingTimeInterval(30))
  }

  private func dispatcher(_ provider: RecordingRings) -> CallRingDispatcher {
    CallRingDispatcher(
      provider: provider, wall: { now }, monotonic: { start }, automatic: false)
  }

  @Test func anIncomingRingEndsWhenTheCallerHangsUp() async {
    let provider = RecordingRings()
    let rings = dispatcher(provider)
    let system = EndingSystem { rings.end(eventId: $0, reason: $1) }
    let ring = ring(eventId: "$ring")
    #expect(await rings.reportIncoming(ring) == .ringing)
    let (stream, continuation) = AsyncStream<IncomingRingSignal>.makeStream()
    let watch = IncomingRingWatch(signals: stream, stop: { continuation.finish() })
    let followed = Task {
      await CallCenter().followIncomingRing(ring: ring, watch: watch, system: system)
    }
    continuation.yield(
      .snapshot(RoomCallState(isActive: true, participants: ["@caller:a"])))
    continuation.yield(.update(.idle))
    await followed.value
    #expect(provider.ends.map(\.1) == [.remoteEnded])
    #expect(!rings.isActive(provider.incoming[0].id))
  }

  @Test func anIncomingRingEndsOnAStopRingEvent() async {
    let provider = RecordingRings()
    let rings = dispatcher(provider)
    let system = EndingSystem { rings.end(eventId: $0, reason: $1) }
    let ring = ring(eventId: "$stop")
    #expect(await rings.reportIncoming(ring) == .ringing)
    let (stream, continuation) = AsyncStream<IncomingRingSignal>.makeStream()
    let watch = IncomingRingWatch(signals: stream, stop: { continuation.finish() })
    let followed = Task {
      await CallCenter().followIncomingRing(ring: ring, watch: watch, system: system)
    }
    continuation.yield(.stopRing)
    await followed.value
    #expect(provider.ends.map(\.1) == [.remoteEnded])
    #expect(!rings.isActive(provider.incoming[0].id))
  }

  @Test func anIdleSnapshotLeavesTheRingGoing() async {
    let provider = RecordingRings()
    let rings = dispatcher(provider)
    let system = EndingSystem { rings.end(eventId: $0, reason: $1) }
    let ring = ring(eventId: "$wait")
    #expect(await rings.reportIncoming(ring) == .ringing)
    let (stream, continuation) = AsyncStream<IncomingRingSignal>.makeStream()
    let watch = IncomingRingWatch(signals: stream, stop: { continuation.finish() })
    let followed = Task {
      await CallCenter().followIncomingRing(ring: ring, watch: watch, system: system)
    }
    continuation.yield(.snapshot(.idle))
    continuation.finish()
    await followed.value
    #expect(provider.ends.isEmpty)
    #expect(rings.isActive(provider.incoming[0].id))
  }
}

@MainActor
private final class RecordingRings: CallRingProviding {
  var incoming: [ReportedCall] = []
  var ends: [(UUID, CallRingEnd)] = []

  func reportIncoming(_ call: ReportedCall) async throws {
    incoming.append(call)
  }

  func end(_ id: UUID, reason: CallRingEnd) {
    ends.append((id, reason))
  }
}

@MainActor
private final class EndingSystem: CallSystemReporting {
  var onEndedBySystem: (@MainActor (UUID) -> Void)?
  var onMicrophoneMuted: (@MainActor (Bool) -> Void)?
  var onOutputRoute: (@MainActor (CallOutputRoute) -> Void)?
  private let endIncomingRing: (String, CallRingEnd) -> Void

  init(endIncomingRing: @escaping (String, CallRingEnd) -> Void) {
    self.endIncomingRing = endIncomingRing
  }

  func reportStarted(_ id: UUID, roomId: String, title: String, hasVideo: Bool) async {}
  func reportConnected(_ id: UUID) {}
  func reportEnded(_ id: UUID) async {}
  func endIncoming(eventId: String, as reason: CallRingEnd) {
    endIncomingRing(eventId, reason)
  }
  func reportMicrophoneMuted(_ muted: Bool) {}
  func applyOutputRoute(_ route: CallOutputRoute) {}
  func currentOutputRoute() -> CallOutputRoute { .speaker }
}
