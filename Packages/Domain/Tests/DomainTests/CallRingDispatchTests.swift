import Foundation
import Testing

@testable import Domain

@MainActor
struct CallRingDispatchTests {
  private let start = ContinuousClock.now
  private let trueNow = Date(timeIntervalSince1970: 1_000_000)

  private func ring(
    roomId: String = "!r:a", eventId: String = "$ring", name: String = "Team",
    expiresIn: TimeInterval = 30
  ) -> CallRing {
    CallRing(
      roomId: roomId, eventId: eventId, roomName: name, isVoice: false,
      expiresAt: trueNow.addingTimeInterval(expiresIn))
  }

  private func dispatcher(
    provider: FakeRings, wall: Date? = nil, mono: ContinuousClock.Instant? = nil
  ) -> CallRingDispatcher {
    let wallNow = wall ?? trueNow
    let monoNow = mono ?? start
    return CallRingDispatcher(
      provider: provider,
      wall: { wallNow },
      monotonic: { monoNow },
      automatic: false)
  }

  @Test func concurrentReportsOfTheSameRingMakeOneCall() async {
    let provider = FakeRings()
    provider.holdReports = true
    let calls = dispatcher(provider: provider)
    let incoming = ring()
    async let first = calls.reportIncoming(incoming)
    await provider.waitUntilReporting()
    let second = await calls.reportIncoming(incoming)
    provider.resume()
    let opened = await first
    #expect(opened == .ringing)
    #expect(second == .answeredElsewhere)
    #expect(provider.incoming.count == 1)
    #expect(provider.incoming[0].handle == "!r:a")
  }

  @Test func aRingDeliveredAgainAfterDeclineOrAnswerDoesNotRing() async {
    let provider = FakeRings()
    let calls = dispatcher(provider: provider)
    let incoming = ring()
    #expect(await calls.reportIncoming(incoming) == .ringing)
    let id = provider.incoming[0].id
    #expect(calls.decline(id)?.eventId == "$ring")
    #expect(await calls.reportIncoming(incoming) == .answeredElsewhere)
    #expect(calls.answer(id) == nil)
    #expect(provider.incoming.count == 1)
  }

  @Test func answeringThenDeliveringTheSameRingDoesNotRing() async {
    let provider = FakeRings()
    let calls = dispatcher(provider: provider)
    let incoming = ring(eventId: "$answered")
    #expect(await calls.reportIncoming(incoming) == .ringing)
    #expect(calls.answer(provider.incoming[0].id)?.eventId == "$answered")
    #expect(await calls.reportIncoming(incoming) == .answeredElsewhere)
    #expect(provider.incoming.count == 1)
  }

  @Test func twoRoomsWithTheSameNameHaveDifferentHandles() async {
    let provider = FakeRings()
    let calls = dispatcher(provider: provider)
    #expect(await calls.reportIncoming(ring(roomId: "!a:s", eventId: "$a")) == .ringing)
    #expect(await calls.reportIncoming(ring(roomId: "!b:s", eventId: "$b")) == .ringing)
    #expect(provider.incoming.map(\.handle) == ["!a:s", "!b:s"])
    #expect(provider.incoming.map(\.callerName) == ["Team", "Team"])
  }

  @Test func aClockFiveMinutesFastStillRingsForTheRemainingLifetime() async {
    let clock = MutableClock(wall: trueNow.addingTimeInterval(5 * 60), mono: start)
    let provider = FakeRings()
    let calls = CallRingDispatcher(
      provider: provider, wall: { clock.wall }, monotonic: { clock.mono }, automatic: false)
    let life = ring().lifetime(at: clock.wall, monotonic: start)
    #expect(life?.remaining == 30)
    #expect(await calls.reportIncoming(ring()) == .ringing)
    clock.mono = start.advanced(by: .seconds(29))
    clock.wall = trueNow.addingTimeInterval(10 * 60)
    calls.expireDue()
    #expect(provider.ends.isEmpty)
    clock.mono = start.advanced(by: .seconds(31))
    calls.expireDue()
    #expect(provider.ends.map(\.1) == [.unanswered])
  }

  @Test func anAlreadyHandledPushIsEndedWithTheRoomName() async {
    let provider = FakeRings()
    let calls = dispatcher(provider: provider)
    let incoming = ring()
    await calls.acknowledge(incoming, as: .answeredElsewhere)
    #expect(provider.incoming.map(\.handle) == ["!r:a"])
    #expect(provider.incoming.map(\.callerName) == ["Team"])
    #expect(provider.ends.map(\.1) == [.answeredElsewhere])
    await calls.acknowledge(incoming, as: .remoteEnded)
    #expect(provider.ends.map(\.1) == [.answeredElsewhere, .remoteEnded])
    #expect(calls.consumeAcknowledgement(provider.incoming[0].id))
  }
}

@MainActor
private final class MutableClock {
  var wall: Date
  var mono: ContinuousClock.Instant

  init(wall: Date, mono: ContinuousClock.Instant) {
    self.wall = wall
    self.mono = mono
  }
}

@MainActor
private final class FakeRings: CallRingProviding {
  var incoming: [ReportedCall] = []
  var ends: [(UUID, CallRingEnd)] = []
  var holdReports = false
  private var reporting: CheckedContinuation<Void, Never>?
  private var gate: CheckedContinuation<Void, Never>?

  func reportIncoming(_ call: ReportedCall) async throws {
    incoming.append(call)
    reporting?.resume()
    reporting = nil
    if holdReports {
      await withCheckedContinuation { gate = $0 }
    }
  }

  func waitUntilReporting() async {
    if !incoming.isEmpty { return }
    await withCheckedContinuation { reporting = $0 }
  }

  func resume() {
    gate?.resume()
    gate = nil
  }

  func end(_ id: UUID, reason: CallRingEnd) {
    ends.append((id, reason))
  }
}

@MainActor
struct CallRingEndingTests {
  private let now = Date(timeIntervalSince1970: 1_700_000_000)
  private let start = ContinuousClock.now

  private final class Rings: CallRingProviding {
    var ends: [CallRingEnd] = []
    var whileReporting: (() -> Void)?

    func reportIncoming(_ call: ReportedCall) async throws {
      whileReporting?()
    }

    func end(_ id: UUID, reason: CallRingEnd) { ends.append(reason) }
  }

  private func ring(_ eventId: String, room: String = "!r:a") -> CallRing {
    CallRing(
      roomId: room, eventId: eventId, roomName: "Team", isVoice: false,
      expiresAt: now.addingTimeInterval(30))
  }

  private func dispatcher(
    _ rings: Rings, finished: Box
  ) -> CallRingDispatcher {
    let dispatcher = CallRingDispatcher(
      provider: rings, wall: { now }, monotonic: { start }, automatic: false)
    dispatcher.onFinished = { ring, reason in finished.ends.append((ring.eventId, reason)) }
    return dispatcher
  }

  private final class Box {
    var ends: [(String, CallRingEnd?)] = []
  }

  @Test func aRingEndsOnceWhateverComesFirst() async {
    let rings = Rings()
    let finished = Box()
    let dispatcher = dispatcher(rings, finished: finished)
    _ = await dispatcher.reportIncoming(ring("$1"))
    dispatcher.end(eventId: "$1", reason: .answeredElsewhere)
    dispatcher.end(eventId: "$1", reason: .declinedElsewhere)
    dispatcher.endRoom("!r:a")
    #expect(rings.ends == [.answeredElsewhere])
    #expect(finished.ends.map(\.1) == [.answeredElsewhere])
  }

  @Test func anEndBeforeTheSystemShowsTheRingIsReportedAfter() async {
    let rings = Rings()
    let finished = Box()
    let dispatcher = dispatcher(rings, finished: finished)
    var endsWhileReporting: [CallRingEnd] = []
    rings.whileReporting = {
      dispatcher.end(eventId: "$1", reason: .declinedElsewhere)
      endsWhileReporting = rings.ends
    }
    _ = await dispatcher.reportIncoming(ring("$1"))
    #expect(endsWhileReporting.isEmpty)
    #expect(rings.ends == [.declinedElsewhere])
    #expect(!dispatcher.isRinging(eventId: "$1"))
  }

  @Test func ringsOfTwoRoomsStaySeparate() async {
    let rings = Rings()
    let dispatcher = dispatcher(rings, finished: Box())
    _ = await dispatcher.reportIncoming(ring("$1"))
    _ = await dispatcher.reportIncoming(ring("$2", room: "!other:a"))
    dispatcher.end(eventId: "$1", reason: .answeredElsewhere)
    #expect(!dispatcher.isRinging(eventId: "$1"))
    #expect(dispatcher.isRinging(eventId: "$2"))
  }

  @Test func aResetEndsEveryRingWithoutReportingIt() async {
    let rings = Rings()
    let finished = Box()
    let dispatcher = dispatcher(rings, finished: finished)
    _ = await dispatcher.reportIncoming(ring("$1"))
    _ = await dispatcher.reportIncoming(ring("$2", room: "!other:a"))
    dispatcher.reset()
    #expect(rings.ends.isEmpty)
    #expect(finished.ends.map(\.0).sorted() == ["$1", "$2"])
    #expect(!dispatcher.isRinging(eventId: "$1"))
  }
}
