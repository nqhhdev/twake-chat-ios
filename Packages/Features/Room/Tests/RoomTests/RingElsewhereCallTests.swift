import Domain
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct RingElsewhereCallTests {
  private final class History: CallHistoryStoring, @unchecked Sendable {
    private var stored: [CallHistoryRecord] = []
    func records() -> [CallHistoryRecord] { stored }
    func remember(_ record: CallHistoryRecord) { stored.append(record) }
  }

  private final class Session: CallWidgetSession, @unchecked Sendable {
    let url = URL(string: "https://call.example.org/room")!
    let userId = "@me:example.org"
    let widgetId: String? = nil
    private(set) var ended = false
    let (declines, decline) = AsyncStream<Void>.makeStream()
    func messagesToWidget() async -> AsyncStream<String> { AsyncStream { $0.finish() } }
    func receiveFromWidget(_ message: String) async {}
    func peerDecline() async -> AsyncStream<Void> { declines }
    func end() async {
      ended = true
      decline.finish()
    }
  }

  private final class Watched {
    let signals: AsyncStream<IncomingRingSignal>.Continuation
    let watch: IncomingRingWatch
    private(set) var followed: Task<Void, Never>?

    init() {
      let (stream, continuation) = AsyncStream<IncomingRingSignal>.makeStream()
      signals = continuation
      watch = IncomingRingWatch(signals: stream, stop: { continuation.finish() })
    }

    func follow(_ ring: CallRing, on harness: Harness) {
      let center = harness.center
      let reporter = harness.reporter
      let watch = watch
      followed = Task {
        await center.followIncomingRing(ring: ring, watch: watch, system: reporter)
      }
    }
  }

  @MainActor
  private final class Harness {
    let provider = FakeCallProvider()
    let clock = TestClock()
    let history = History()
    let session = FakeAudioSession()
    let reporter: CallKitReporter
    let center: CallCenter
    var answered: [String] = []
    var answerEnds: [CallAnswerEnd] = []

    init() {
      let audio = AudioSessionCoordinator(session: session)
      let reporter = CallKitReporter(provider: provider, audio: audio, clock: clock)
      self.reporter = reporter
      let center = CallCenter(audio: audio, system: reporter, history: history, clock: clock)
      self.center = center
      reporter.onAnswer = { [weak self] in self?.answered.append($0.eventId) }
      reporter.onAnswerEnded = { [weak self] _, end in self?.answerEnds.append(end) }
      reporter.onIncomingEnded = { ring, reason in center.ringEnded(ring, as: reason) }
    }

    func ring(_ event: String = "$one", room: String = "!a") async throws -> (CallRing, UUID) {
      let ring = CallRing(
        roomId: room, eventId: event, roomName: "Team", isVoice: false,
        expiresAt: Date().addingTimeInterval(60))
      #expect(await reporter.reportIncoming(ring) == .ringing)
      return (ring, try #require(provider.incomingIds.last))
    }
  }

  @Test(arguments: [
    (IncomingRingSignal.answeredElsewhere, CallRingEnd.answeredElsewhere),
    (.declinedElsewhere, .declinedElsewhere),
  ])
  func aRingHandledElsewhereEndsOnceAndIsNotMissed(
    signal: IncomingRingSignal, reason: CallRingEnd
  ) async throws {
    let harness = Harness()
    let (ring, id) = try await harness.ring()
    let watched = Watched()
    watched.follow(ring, on: harness)
    watched.signals.yield(signal)
    watched.signals.yield(.stopRing)
    await watched.followed?.value
    #expect(harness.provider.endReasons(of: id) == [reason])
    #expect(harness.history.records().isEmpty)
  }

  @Test func aCallerHangingUpLeavesOneMissedCall() async throws {
    let harness = Harness()
    let (ring, id) = try await harness.ring()
    let watched = Watched()
    watched.follow(ring, on: harness)
    watched.signals.yield(.stopRing)
    await watched.followed?.value
    harness.reporter.endIncoming(roomId: "!a")
    #expect(harness.provider.endReasons(of: id) == [.remoteEnded])
    #expect(harness.history.records().map(\.outcome) == [.missed])
  }

  @Test func answeringJustAsTheRingEndsElsewhereJoinsNothing() async throws {
    let harness = Harness()
    let (ring, id) = try await harness.ring()
    harness.reporter.endIncoming(eventId: ring.eventId, as: .answeredElsewhere)
    harness.provider.answer(id)
    #expect(harness.answered.isEmpty)
    #expect(harness.reporter.pendingAnswer(roomId: "!a") == nil)
    #expect(harness.provider.endReasons(of: id) == [.answeredElsewhere])
  }

  @Test func answeringHereStopsTheWatchAndIgnoresWhatComesLater() async throws {
    let harness = Harness()
    let (ring, id) = try await harness.ring()
    let watched = Watched()
    watched.follow(ring, on: harness)
    watched.signals.yield(.snapshot(.idle))
    harness.provider.answer(id)
    watched.signals.yield(.answeredElsewhere)
    await watched.followed?.value
    #expect(harness.answered == [ring.eventId])
    #expect(harness.provider.endReasons(of: id).isEmpty)
  }

  @Test func anEndForOneRingLeavesTheOtherRinging() async throws {
    let harness = Harness()
    let (first, firstId) = try await harness.ring("$one", room: "!a")
    let (second, secondId) = try await harness.ring("$two", room: "!b")
    let watched = Watched()
    watched.follow(first, on: harness)
    let other = Watched()
    other.follow(second, on: harness)
    watched.signals.yield(.declinedElsewhere)
    await watched.followed?.value
    #expect(harness.provider.endReasons(of: firstId) == [.declinedElsewhere])
    #expect(harness.provider.endReasons(of: secondId).isEmpty)
    #expect(harness.reporter.isRinging(second))
    other.watch.cancel()
    await other.followed?.value
  }

  @Test func aProviderResetEndsEveryCallAndReleasesTheAudio() async throws {
    let harness = Harness()
    let session = Session()
    let (_, answeredId) = try await harness.ring("$one", room: "!a")
    harness.provider.answer(answeredId)
    let (ringing, _) = try await harness.ring("$two", room: "!b")
    await harness.center.start(
      ActiveCall(session: session, title: "C"), roomId: "!c", system: harness.reporter)
    harness.reporter.providerReset()
    await harness.center.systemEnd?.value
    #expect(harness.center.call == nil)
    #expect(session.ended)
    #expect(harness.answerEnds == [.endedBySystem])
    #expect(!harness.reporter.isRinging(ringing))
    #expect(harness.reporter.pendingAnswer(roomId: "!a") == nil)
    #expect(!harness.center.audio.isInCall)
    harness.clock.advance(by: CallKitReporter.answerTimeout)
    #expect(harness.answerEnds == [.endedBySystem])
  }

  @Test func aDeclinedOutgoingCallSaysSoThenCloses() async throws {
    let harness = Harness()
    let session = Session()
    let call = ActiveCall(session: session, title: "Bob")
    await harness.center.start(call, roomId: "!a", system: harness.reporter)
    session.decline.yield(())
    session.decline.finish()
    await harness.center.peerWatch?.value
    #expect(call.isDeclined)
    #expect(call.postedToWidget.contains { $0.contains("im.vector.hangup") })
    #expect(harness.center.call != nil)
    await harness.center.fromWidget(
      #"{"api":"fromWidget","action":"io.element.close"}"#, callId: call.id)
    #expect(harness.center.call != nil)
    harness.clock.advance(by: CallCenter.declinedNoticeTime)
    await harness.center.declineNotice?.value
    await harness.center.systemEnd?.value
    #expect(harness.center.call == nil)
    #expect(session.ended)
    #expect(harness.history.records().map(\.outcome) == [.outgoing])
  }

  @Test func leavingACallStopsWatchingForADecline() async throws {
    let harness = Harness()
    let session = Session()
    await harness.center.start(
      ActiveCall(session: session, title: "Bob"), roomId: "!a", system: harness.reporter)
    let watching = harness.center.peerWatch
    await harness.center.end()
    await watching?.value
    #expect(harness.center.peerWatch == nil)
  }
}
