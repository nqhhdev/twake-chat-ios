import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct CallKitReporterTests {
  private final class Session: CallWidgetSession, @unchecked Sendable {
    let url = URL(string: "https://call.example.org/room")!
    let userId = "@me:example.org"
    let widgetId: String? = nil
    private(set) var ended = false
    func messagesToWidget() async -> AsyncStream<String> { AsyncStream { $0.finish() } }
    func receiveFromWidget(_ message: String) async {}
    func end() async { ended = true }
  }

  private actor Gate {
    private var opened = false
    private var arrived = false

    func wait(sourceLocation: SourceLocation = #_sourceLocation) async {
      arrived = true
      await waitUntil(ignoringCancellation: true, sourceLocation: sourceLocation) { opened }
    }

    func reached(sourceLocation: SourceLocation = #_sourceLocation) async {
      await waitUntil(sourceLocation: sourceLocation) { arrived }
    }

    func open() {
      opened = true
    }
  }

  private actor Calls: RoomCallRepository {
    let failure: RoomCallError?
    let session = Session()
    private(set) var opened: [CallIntent] = []
    private var onOpen: (@MainActor @Sendable () -> Void)?
    private var gate: Gate?

    func holdFirstOpen(_ gate: Gate) { self.gate = gate }

    init(failure: RoomCallError? = nil) { self.failure = failure }

    func whileOpening(_ body: @escaping @MainActor @Sendable () -> Void) { onOpen = body }

    func isAvailable() async -> Bool { true }

    func callStates(roomId: String) async -> AsyncStream<RoomCallState> {
      AsyncStream { $0.finish() }
    }

    func availability() async -> CallAvailability {
      await isAvailable() ? .available : .unknown
    }

    func passiveAvailability() async -> CallAvailability { await availability() }

    func decline(roomId: String, notificationEventId: String) async {}

    func runningCallIsVoice(roomId: String) async -> Bool? { nil }

    func runningCallWindow(roomId: String) async -> RunningCallWindow? { nil }

    func participants(roomId: String, userIds: [String]) async -> [CallParticipant] {
      userIds.map { CallParticipant(id: $0) }
    }

    func incomingRingSignals(roomId: String, ringEventId: String) async -> IncomingRingWatch {
      IncomingRingWatch(signals: AsyncStream { $0.finish() }) {}
    }

    func open(roomId: String, intent: CallIntent, presentation: CallPresentation)
      async throws(RoomCallError)
      -> any CallWidgetSession
    {
      opened.append(intent)
      await onOpen?()
      if let gate, opened.count == 1 { await gate.wait() }
      if let failure { throw failure }
      return session
    }
  }

  @MainActor
  private final class Harness {
    let provider = FakeCallProvider()
    let clock = TestClock()
    let session = FakeAudioSession()
    let audio: AudioSessionCoordinator
    let reporter: CallKitReporter
    let center: CallCenter
    var ended: [(String, CallAnswerEnd)] = []

    init(attached: Bool = true) {
      let audio = AudioSessionCoordinator(session: session)
      self.audio = audio
      let reporter = CallKitReporter(provider: provider, audio: audio, clock: clock)
      self.reporter = reporter
      let center = CallCenter(audio: audio, system: reporter)
      self.center = center
      guard attached else { return }
      reporter.onAnswer = { center.pendingJoinRoomId = $0.roomId }
      reporter.onAnswerEnded = { [weak self] ring, end in
        self?.ended.append((ring.roomId, end))
        if center.pendingJoinRoomId == ring.roomId { center.pendingJoinRoomId = nil }
      }
    }

    func ring(_ roomId: String = "!a", event: String? = nil) async throws -> UUID {
      let ring = CallRing(
        roomId: roomId, eventId: event ?? "$\(roomId)", roomName: "Team", isVoice: false,
        expiresAt: Date().addingTimeInterval(60))
      #expect(await reporter.reportIncoming(ring) == .ringing)
      return try #require(provider.incomingIds.last)
    }

    func room(_ roomId: String = "!a", calls: Calls) async -> RoomCallViewModel {
      let model = RoomCallViewModel(
        roomId: roomId, repository: calls, system: reporter, center: center)
      await model.load()
      return model
    }
  }

  @Test func aCallBackStartsANewCall() async {
    let harness = Harness()
    let calls = Calls()
    let model = await harness.room(calls: calls)
    harness.center.requestCallBack(roomId: "!a")
    await model.joinIfAnswered(title: "Team")
    let opened = await calls.opened
    #expect(opened == [.start])
    #expect(harness.center.pendingJoinRoomId == nil)
  }

  @Test func anAnsweredRingIsJoinedOnTheRingingCall() async throws {
    let harness = Harness()
    let calls = Calls()
    let id = try await harness.ring()
    harness.provider.answer(id)
    let room = await harness.room(calls: calls)
    await room.joinIfAnswered(title: "Team")
    #expect(await calls.opened == [.join])
    #expect(room.activeCall != nil)
    #expect(harness.provider.startedIds.isEmpty)
    #expect(harness.reporter.pendingAnswer(roomId: "!a") == nil)
    harness.clock.advance(by: CallKitReporter.answerTimeout)
    #expect(harness.provider.endReasons(of: id).isEmpty)
    #expect(harness.ended.isEmpty)
  }

  @Test func hangingUpBeforeTheJoinJoinsNothingAndTheNextCallIsNew() async throws {
    let harness = Harness()
    let calls = Calls()
    let id = try await harness.ring()
    harness.provider.answer(id)
    harness.provider.end(id)
    #expect(harness.center.pendingJoinRoomId == nil)
    #expect(harness.ended.map(\.1) == [.endedBySystem])
    let room = await harness.room(calls: calls)
    await room.joinIfAnswered(title: "Team")
    #expect(await calls.opened.isEmpty)
    await room.open(title: "Team")
    let started = try #require(harness.provider.startedIds.first)
    #expect(started != id)
    #expect(started == room.activeCall?.id)
  }

  @Test func hangingUpWhileTheCallOpensJoinsNothing() async throws {
    let harness = Harness()
    let calls = Calls()
    let id = try await harness.ring()
    harness.provider.answer(id)
    let provider = harness.provider
    await calls.whileOpening { provider.end(id) }
    let room = await harness.room(calls: calls)
    await room.joinIfAnswered(title: "Team")
    #expect(harness.center.call == nil)
    #expect(calls.session.ended)
    #expect(harness.provider.startedIds.isEmpty)
  }

  @Test func aRingAnsweredWhileTheHungUpJoinStillOpensIsJoinedAfterIt() async throws {
    let harness = Harness()
    let calls = Calls()
    let gate = Gate()
    await calls.holdFirstOpen(gate)
    let first = try await harness.ring(event: "$one")
    harness.provider.answer(first)
    let room = await harness.room(calls: calls)
    let opening = Task { await room.joinIfAnswered(title: "Team") }
    await gate.reached()
    harness.provider.end(first)
    let second = try await harness.ring(event: "$two")
    harness.provider.answer(second)
    await room.joinIfAnswered(title: "Team")
    await gate.open()
    await opening.value
    #expect(await calls.opened == [.join, .join])
    #expect(room.activeCall != nil)
    #expect(harness.reporter.pendingAnswer(roomId: "!a") == nil)
    #expect(harness.provider.startedIds.isEmpty)
    #expect(harness.provider.endReasons(of: second).isEmpty)
  }

  @Test func anOutgoingOpenOvertakenByAnAnswerDoesNotStart() async throws {
    let harness = Harness()
    let outgoing = Calls()
    let gate = Gate()
    await outgoing.holdFirstOpen(gate)
    let current = await harness.room("!a", calls: outgoing)
    let opening = Task { await current.open(title: "A") }
    await gate.reached()
    let id = try await harness.ring("!b")
    harness.provider.answer(id)
    let incoming = await harness.room("!b", calls: Calls())
    await incoming.joinIfAnswered(title: "B")
    await gate.open()
    await opening.value
    #expect(harness.center.roomId == "!b")
    #expect(outgoing.session.ended)
    #expect(harness.provider.startedIds.isEmpty)
    #expect(harness.provider.endReasons(of: id).isEmpty)
  }

  @Test func aRingStillGoingWhenTheAppAttachesIsFollowed() async throws {
    let harness = Harness(attached: false)
    _ = try await harness.ring("!a")
    let gone = try await harness.ring("!gone")
    harness.provider.end(gone)
    var followed: [String] = []
    harness.reporter.onRinging = { followed.append($0.roomId) }
    #expect(followed == ["!a"])
  }

  @Test(arguments: [RoomCallError.notAllowed, .notJoined, .failed])
  func aFailedJoinEndsTheSystemCallAtOnce(_ failure: RoomCallError) async throws {
    let harness = Harness()
    let id = try await harness.ring()
    harness.provider.answer(id)
    let room = await harness.room(calls: Calls(failure: failure))
    await room.joinIfAnswered(title: "Team")
    #expect(harness.provider.endReasons(of: id) == [.failed])
    #expect(room.errorMessage != nil)
    #expect(harness.ended.map(\.1) == [.failed])
  }

  @Test(arguments: [true, false])
  func answeringDuringAnotherCallReplacesItWithoutAsking(systemEndsFirst: Bool) async throws {
    let harness = Harness()
    let current = await harness.room("!a", calls: Calls())
    await current.open(title: "A")
    let old = try #require(current.activeCall?.id)
    let id = try await harness.ring("!b")
    if systemEndsFirst { harness.provider.end(old) }
    harness.provider.answer(id)
    let calls = Calls()
    let incoming = await harness.room("!b", calls: calls)
    await incoming.joinIfAnswered(title: "B")
    #expect(incoming.replaceCallPrompt == nil)
    #expect(harness.center.roomId == "!b")
    #expect(await calls.opened == [.join])
    #expect(harness.provider.endReasons(of: id).isEmpty)
    #expect(harness.reporter.pendingAnswer(roomId: "!b") == nil)
  }

  @Test func answeringANewRingOfTheRoomInACallJoinsAgain() async throws {
    let harness = Harness()
    let calls = Calls()
    let room = await harness.room(calls: calls)
    await room.open(title: "Team")
    let id = try await harness.ring()
    harness.provider.answer(id)
    await room.joinIfAnswered(title: "Team")
    #expect(await calls.opened == [.start, .join])
    #expect(harness.reporter.pendingAnswer(roomId: "!a") == nil)
  }

  @Test func twoAnswersExpireEachOnItsOwnTime() async throws {
    let harness = Harness()
    let first = try await harness.ring("!a")
    harness.provider.answer(first)
    harness.clock.advance(by: .seconds(20))
    let second = try await harness.ring("!b")
    harness.provider.answer(second)
    harness.clock.advance(by: .seconds(10))
    _ = await harness.provider.first { $0 == .ended(first, .failed) }
    #expect(harness.provider.endReasons(of: second).isEmpty)
    #expect(harness.ended.map(\.0) == ["!a"])
    harness.clock.advance(by: .seconds(20))
    _ = await harness.provider.first { $0 == .ended(second, .failed) }
    #expect(harness.ended.map(\.1) == [.expired, .expired])
    #expect(harness.provider.endReasons(of: first) == [.failed])
  }

  @Test func anAnswerGivenBeforeTheAppAttachesIsDelivered() async throws {
    let harness = Harness(attached: false)
    let gone = try await harness.ring("!gone")
    harness.provider.answer(gone)
    harness.provider.end(gone)
    let id = try await harness.ring()
    harness.provider.answer(id)
    var delivered: [String] = []
    harness.reporter.onAnswer = { delivered.append($0.roomId) }
    #expect(delivered == ["!a"])
  }

  @Test func aDeclineGivenBeforeTheAppAttachesIsDelivered() async throws {
    let harness = Harness(attached: false)
    let id = try await harness.ring()
    harness.provider.end(id)
    var declined: [String] = []
    harness.reporter.onDecline = { declined.append($0.roomId) }
    #expect(declined == ["!a"])
  }

  @Test func anUnansweredRingExpires() async throws {
    let harness = Harness()
    let id = try await harness.ring()
    harness.clock.advance(by: .seconds(61))
    _ = await harness.provider.first { $0 == .ended(id, .unanswered) }
    #expect(harness.ended.isEmpty)
  }

  @Test func theSameRingRingsOnce() async throws {
    let harness = Harness()
    _ = try await harness.ring()
    let again = CallRing(
      roomId: "!a", eventId: "$!a", roomName: "Team", isVoice: false,
      expiresAt: Date().addingTimeInterval(60))
    let delivery = await harness.reporter.reportIncoming(again)
    #expect(delivery == .answeredElsewhere)
    await harness.reporter.acknowledgePush(again, as: delivery)
    #expect(harness.provider.incomingIds.count == 2)
    let acknowledged = try #require(harness.provider.incomingIds.last)
    #expect(harness.provider.endReasons(of: acknowledged) == [.answeredElsewhere])
  }

  @Test func anAnswerForAnUnknownCallIsEnded() {
    let harness = Harness()
    let id = UUID()
    harness.provider.answer(id)
    #expect(harness.provider.endReasons(of: id) == [.failed])
  }

  @Test func anUnusablePushIsReportedAndEnded() async throws {
    let harness = Harness()
    await harness.reporter.reportUnusable()
    let id = try #require(harness.provider.incomingIds.first)
    #expect(harness.provider.actions == [.incoming(id, nil), .ended(id, .failed)])
  }

  @Test func anOutgoingCallIsStartedConnectedAndEnded() async throws {
    let harness = Harness()
    let id = UUID()
    var endedBySystem: [UUID] = []
    harness.reporter.onEndedBySystem = { endedBySystem.append($0) }
    await harness.reporter.reportStarted(id, roomId: "!a", title: "Team", hasVideo: true)
    harness.reporter.reportConnected(id)
    let update = CallProviderUpdate(handle: "!a", title: "Team", hasVideo: true)
    #expect(
      harness.provider.actions
        == [.start(id, update), .updated(id, update), .startedConnecting(id), .connected(id)])
    await harness.reporter.reportEnded(id)
    #expect(harness.provider.actions.last == .end(id))
    #expect(endedBySystem.isEmpty)
    harness.provider.end(id)
    #expect(endedBySystem == [id])
  }

  @Test func aRefusedEndRequestReportsTheCallEnded() async {
    let harness = Harness()
    let id = UUID()
    harness.provider.endRequestFails = true
    await harness.reporter.reportStarted(id, roomId: "!a", title: "Team", hasVideo: true)
    await harness.reporter.reportEnded(id)
    #expect(harness.provider.endReasons(of: id) == [.remoteEnded])
  }

  @Test func muteAndRouteGoBothWays() async {
    let harness = Harness()
    let id = UUID()
    var muted: [Bool] = []
    var routes: [CallOutputRoute] = []
    harness.reporter.onMicrophoneMuted = { muted.append($0) }
    harness.reporter.onOutputRoute = { routes.append($0) }
    await harness.reporter.reportStarted(id, roomId: "!a", title: "Team", hasVideo: true)
    harness.reporter.reportMicrophoneMuted(true)
    _ = await harness.provider.first { $0 == .muted(id, true) }
    harness.reporter.providerMuted(true)
    harness.reporter.providerStarted(video: false)
    #expect(harness.session.mode == .voiceChat)
    for route in [CallOutputRoute.speaker, .earpiece, .bluetooth] {
      harness.reporter.applyOutputRoute(route)
    }
    harness.provider.activateAudio()
    #expect(muted == [true])
    #expect(routes == [.bluetooth])
  }

  @Test func answeringOnlyConfiguresTheSessionAndCallKitActivatesIt() async throws {
    let harness = Harness()
    let id = try await harness.ring()

    harness.provider.answer(id)

    #expect(harness.session.category == .playAndRecord)
    #expect(harness.session.activations.isEmpty)
    #expect(!harness.audio.isCallAudioActive)
    harness.provider.activateAudio()
    #expect(harness.audio.isCallAudioActive)
    harness.provider.deactivateAudio()
    #expect(!harness.audio.isCallAudioActive)
    #expect(harness.session.activations.isEmpty)
  }

  @Test func anOutgoingCallNeverActivatesTheSessionAndReleasesItAtTheEnd() async throws {
    let harness = Harness()
    let room = await harness.room(calls: Calls())
    await room.open(title: "Team")
    harness.provider.events?.providerStarted(video: true)
    harness.provider.activateAudio()
    #expect(harness.session.activations.isEmpty)
    #expect(room.activeCall?.postedToWidget.count == 1)

    await harness.center.end()

    #expect(harness.session.activations == [false])
    #expect(!harness.audio.isInCall)
  }

  @Test func aCallAnsweredAndHungUpBeforeItsJoinReleasesTheSession() async throws {
    let harness = Harness()
    let id = try await harness.ring()
    harness.provider.answer(id)

    harness.provider.end(id)

    #expect(harness.session.activations == [false])
    #expect(!harness.audio.isInCall)
  }

  @Test func theChosenRouteIsAppliedAgainWhenTheAudioStarts() {
    let harness = Harness()
    harness.reporter.applyOutputRoute(.bluetooth)

    harness.provider.activateAudio()

    #expect(harness.session.usedRoutes == [.bluetooth, .bluetooth])
  }

  @Test func anAnswerHungUpAtOnceKeepsTheOutgoingCallThatIsStillOpening() async throws {
    let harness = Harness()
    let outgoing = Calls()
    let gate = Gate()
    await outgoing.holdFirstOpen(gate)
    let current = await harness.room("!a", calls: outgoing)
    let opening = Task { await current.open(title: "A") }
    await gate.reached()
    let id = try await harness.ring("!b")
    harness.provider.answer(id)
    harness.provider.end(id)
    await gate.open()
    await opening.value
    #expect(harness.center.roomId == "!a")
    #expect(!outgoing.session.ended)
    #expect(harness.provider.startedIds.count == 1)
  }

  @Test func anAnswerJoinedAndEndedStillDropsTheOlderOutgoingCall() async throws {
    let harness = Harness()
    let outgoing = Calls()
    let gate = Gate()
    await outgoing.holdFirstOpen(gate)
    let current = await harness.room("!a", calls: outgoing)
    let opening = Task { await current.open(title: "A") }
    await gate.reached()
    let id = try await harness.ring("!b")
    harness.provider.answer(id)
    let incoming = await harness.room("!b", calls: Calls())
    await incoming.joinIfAnswered(title: "B")
    await harness.center.end()
    await gate.open()
    await opening.value
    #expect(harness.center.call == nil)
    #expect(outgoing.session.ended)
  }

  @Test func aLateStartActionWithoutACallClaimsNothing() {
    let harness = Harness()

    harness.provider.events?.providerStarted(video: true)

    #expect(!harness.audio.isInCall)
    #expect(harness.session.categoryChanges == 0)
  }
}
