import AVFoundation
import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import SwiftUI
import Testing
import os

@testable import Room

private let hangUpMessage = #"{"api":"fromWidget","action":"im.vector.hangup","data":{}}"#
private let closeMessage = #"{"api":"fromWidget","action":"io.element.close","data":{}}"#
private let joinedMessage = #"{"api":"fromWidget","action":"io.element.join","data":{}}"#

@MainActor
@Suite(.serialized)
struct RoomCallViewModelTests {
  private final class FakeSession: CallWidgetSession, @unchecked Sendable {
    let url = URL(string: "https://call.example.org/room")!
    let userId = "@me:example.org"
    let widgetId: String? = nil
    private(set) var received: [String] = []
    private(set) var ended = false

    func messagesToWidget() async -> AsyncStream<String> { AsyncStream { $0.finish() } }
    func receiveFromWidget(_ message: String) async { received.append(message) }
    func end() async { ended = true }
  }

  private actor FakeCalls: RoomCallRepository {
    var available = true
    var failure: RoomCallError?
    var states: [RoomCallState] = []
    private(set) var opened: [CallIntent] = []
    private(set) var presentations: [CallPresentation] = []
    let session = FakeSession()

    init(available: Bool = true, failure: RoomCallError? = nil, states: [RoomCallState] = []) {
      self.available = available
      self.failure = failure
      self.states = states
    }

    func isAvailable() async -> Bool { available }

    func callStates(roomId: String) async -> AsyncStream<RoomCallState> {
      let states = states
      return AsyncStream { continuation in
        for state in states { continuation.yield(state) }
        continuation.finish()
      }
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
      presentations.append(presentation)
      if let failure { throw failure }
      return session
    }
  }

  private final class FakeSystem: CallSystemReporting {
    var onEndedBySystem: (@MainActor (UUID) -> Void)?
    var onMicrophoneMuted: (@MainActor (Bool) -> Void)?
    var onOutputRoute: (@MainActor (CallOutputRoute) -> Void)?
    private(set) var events: [String] = []
    private(set) var appliedRoutes: [CallOutputRoute] = []
    var route = CallOutputRoute.speaker
    var answer: UUID?

    func pendingAnswer(roomId: String) -> UUID? { answer }

    func reportStarted(_ id: UUID, roomId: String, title: String, hasVideo: Bool) async {
      events.append("started \(title)")
    }
    func reportConnected(_ id: UUID) { events.append("connected") }
    var onReportEnded: (() -> Void)?
    func reportEnded(_ id: UUID) async {
      events.append("ended")
      onReportEnded?()
    }
    func endIncoming(roomId: String) { events.append("endIncoming \(roomId)") }
    func reportMicrophoneMuted(_ muted: Bool) { events.append(muted ? "muted" : "unmuted") }
    func applyOutputRoute(_ route: CallOutputRoute) {
      appliedRoutes.append(route)
      self.route = route
    }
    func currentOutputRoute() -> CallOutputRoute { route }
  }

  private static let active = RoomCallState(isActive: true, participants: ["@bob:example.org"])

  @Test func callsAreHiddenWhenTheServerHasNoFocus() async {
    let viewModel = RoomCallViewModel(
      roomId: "!r", repository: FakeCalls(available: false), center: CallCenter())
    await viewModel.load()
    #expect(!viewModel.isAvailable)
    await viewModel.open(title: "Room")
    #expect(viewModel.activeCall == nil)
  }

  @Test func startingWithNoCallStartsOneAndReportsIt() async {
    let calls = FakeCalls()
    let system = FakeSystem()
    let viewModel = RoomCallViewModel(
      roomId: "!r", repository: calls, system: system, center: CallCenter())
    await viewModel.load()
    #expect(viewModel.actionTitle == "Video call")
    await viewModel.open(title: "Room")
    #expect(await calls.opened == [.start])
    #expect(viewModel.activeCall?.url.absoluteString == "https://call.example.org/room")
    #expect(system.events == ["started Room"])
  }

  @Test func anActiveCallIsJoined() async {
    let calls = FakeCalls(states: [Self.active])
    let viewModel = RoomCallViewModel(
      roomId: "!r", repository: calls, center: CallCenter())
    await viewModel.load()
    await viewModel.watch()
    #expect(viewModel.state == Self.active)
    #expect(viewModel.actionTitle == "Join call")
    #expect(viewModel.participantCount == 1)
    await viewModel.open(title: "Room")
    #expect(await calls.opened == [.join])
  }

  @Test func widgetMessagesGoToTheDriverAndJoiningConnects() async {
    let calls = FakeCalls()
    let system = FakeSystem()
    let viewModel = RoomCallViewModel(
      roomId: "!r", repository: calls, system: system, center: CallCenter())
    await viewModel.load()
    await viewModel.open(title: "Room")
    await viewModel.fromWidget(joinedMessage)
    #expect(calls.session.received == [joinedMessage])
    #expect(system.events == ["started Room", "connected"])
    #expect(viewModel.activeCall != nil)
  }

  @Test(arguments: [hangUpMessage, closeMessage])
  func hangingUpInTheWidgetEndsTheCall(_ message: String) async {
    let calls = FakeCalls()
    let system = FakeSystem()
    let viewModel = RoomCallViewModel(
      roomId: "!r", repository: calls, system: system, center: CallCenter())
    await viewModel.load()
    await viewModel.open(title: "Room")
    await viewModel.fromWidget(message)
    #expect(calls.session.received == [message])
    #expect(calls.session.ended)
    #expect(viewModel.activeCall == nil)
    #expect(system.events == ["started Room", "ended"])
  }

  @Test func endingFromTheSystemClosesTheCall() async {
    let calls = FakeCalls()
    let system = FakeSystem()
    let viewModel = RoomCallViewModel(
      roomId: "!r", repository: calls, system: system, center: CallCenter())
    await viewModel.load()
    await viewModel.open(title: "Room")
    guard let id = viewModel.activeCall?.id else {
      Issue.record("No call was opened")
      return
    }
    await withCheckedContinuation { continuation in
      system.onReportEnded = { continuation.resume() }
      system.onEndedBySystem?(id)
    }
    #expect(calls.session.ended)
    #expect(viewModel.activeCall == nil)
    #expect(system.events == ["started Room", "ended"])
  }

  @Test(arguments: [
    (RoomCallError.notAllowed, "You may not join a call in this chat."),
    (RoomCallError.notJoined, "You are no longer in this chat."),
    (RoomCallError.failed, "The call could not be started. Please try again."),
    (RoomCallError.unavailable, "The call could not be started. Please try again."),
  ])
  func aFailedOpenSaysWhy(_ failure: RoomCallError, _ message: String) async {
    let viewModel = RoomCallViewModel(
      roomId: "!r", repository: FakeCalls(failure: failure), center: CallCenter())
    await viewModel.load()
    await viewModel.open(title: "Room")
    #expect(viewModel.activeCall == nil)
    #expect(viewModel.errorMessage == message)
  }

  @Test func onlyWidgetRequestsCount() {
    #expect(CallWidgetAction.isHangUp(hangUpMessage))
    #expect(!CallWidgetAction.isHangUp(#"{"api":"toWidget","action":"im.vector.hangup"}"#))
    #expect(!CallWidgetAction.isHangUp("not json"))
    #expect(CallWidgetAction.isJoined(joinedMessage))
    #expect(!CallWidgetAction.isJoined(hangUpMessage))
    let posted = CallWidgetAction.deviceMute(audioEnabled: false, widgetId: nil)
    #expect(CallWidgetAction.audioEnabled(posted, api: "toWidget") == false)
    #expect(CallWidgetAction.audioEnabled(posted, api: "fromWidget") == nil)
    let fromWidget =
      #"{"api":"fromWidget","action":"io.element.device_mute","data":{"audio_enabled":true}}"#
    #expect(CallWidgetAction.audioEnabled(fromWidget, api: "fromWidget") == true)
    #expect(
      CallWidgetAction.audioEnabled(
        #"{"api":"fromWidget","action":"io.element.device_mute","response":{},"data":{"audio_enabled":false}}"#,
        api: "fromWidget") == nil)
    #expect(
      CallOutputRoute.matching(portTypes: [AVAudioSession.Port.builtInReceiver.rawValue])
        == .earpiece)
    #expect(
      CallOutputRoute.matching(portTypes: [AVAudioSession.Port.builtInSpeaker.rawValue])
        == .speaker)
    #expect(
      CallOutputRoute.matching(portTypes: [
        AVAudioSession.Port.builtInSpeaker.rawValue, AVAudioSession.Port.bluetoothA2DP.rawValue,
      ]) == .bluetooth)
    #expect(CallAudioPlan.forRing(isVoice: true) == CallAudioPlan(video: false))
    #expect(!CallAudioPlan.forRing(isVoice: true).usesSpeaker)
    #expect(CallAudioPlan.forRing(isVoice: false).usesSpeaker)
    #expect(CallAudioPlan.forRing(isVoice: nil).usesSpeaker)
  }

  @Test func systemMuteTellsTheWidgetAndAWidgetMuteTellsTheSystem() async {
    let calls = FakeCalls()
    let system = FakeSystem()
    let viewModel = RoomCallViewModel(
      roomId: "!r", repository: calls, system: system, center: CallCenter())
    await viewModel.load()
    await viewModel.open(title: "Room")
    await viewModel.fromWidget(joinedMessage)
    system.onMicrophoneMuted?(true)
    let posted = viewModel.activeCall?.postedToWidget ?? []
    #expect(posted.count == 1)
    #expect(CallWidgetAction.audioEnabled(posted[0], api: "toWidget") == false)
    #expect(viewModel.microphoneMuted)
    #expect(system.events == ["started Room", "connected"])
    system.onMicrophoneMuted?(true)
    #expect(viewModel.activeCall?.postedToWidget.count == 1)
    let unmuted =
      #"{"api":"fromWidget","action":"io.element.device_mute","data":{"audio_enabled":true}}"#
    await viewModel.fromWidget(unmuted)
    #expect(calls.session.received == [joinedMessage, unmuted])
    #expect(!viewModel.microphoneMuted)
    #expect(system.events == ["started Room", "connected", "unmuted"])
    #expect(viewModel.activeCall?.postedToWidget.count == 1)
  }

  @Test func changingTheOutputRouteAsksTheSystemAndASystemRouteDoesNot() async {
    let system = FakeSystem()
    let viewModel = RoomCallViewModel(
      roomId: "!r", repository: FakeCalls(), system: system, center: CallCenter())
    await viewModel.load()
    await viewModel.open(title: "Room")
    #expect(viewModel.outputRoute == .speaker)
    viewModel.setOutputRoute(.earpiece)
    #expect(viewModel.outputRoute == .earpiece)
    #expect(system.appliedRoutes == [.earpiece])
    viewModel.setOutputRoute(.earpiece)
    #expect(system.appliedRoutes == [.earpiece])
    system.onOutputRoute?(.bluetooth)
    #expect(viewModel.outputRoute == .bluetooth)
    #expect(system.appliedRoutes == [.earpiece])
  }

  @Test func theCallOutlivesTheRoomScreenAndComesBackFromIt() async {
    let center = CallCenter()
    let system = FakeSystem()
    let first = RoomCallViewModel(
      roomId: "!r", repository: FakeCalls(), system: system, center: center)
    await first.load()
    await first.open(title: "Room")
    let call = first.activeCall
    #expect(call != nil)
    center.minimize()
    #expect(center.isMinimized)

    let reopened = RoomCallViewModel(
      roomId: "!r", repository: FakeCalls(), system: system, center: center)
    await reopened.load()
    #expect(reopened.activeCall === call)
    await reopened.open(title: "Room")
    #expect(!center.isMinimized)
    #expect(center.call === call)
  }

  @Test func anotherRoomDoesNotSeeTheCall() async {
    let center = CallCenter()
    let room = RoomCallViewModel(roomId: "!r", repository: FakeCalls(), center: center)
    await room.load()
    await room.open(title: "Room")
    let other = RoomCallViewModel(roomId: "!other", repository: FakeCalls(), center: center)
    #expect(other.activeCall == nil)
    #expect(center.roomId == "!r")
  }

  @Test func aCallInAnotherRoomAsksBeforeItEndsTheFirst() async {
    let center = CallCenter()
    let first = RoomCallViewModel(roomId: "!r", repository: FakeCalls(), center: center)
    await first.load()
    await first.open(title: "Room")
    let firstCall = first.activeCall
    let second = RoomCallViewModel(roomId: "!other", repository: FakeCalls(), center: center)
    await second.load()
    await second.open(title: "Other")
    #expect(second.replaceCallPrompt == "End the current call?")
    #expect(center.isMinimized)
    #expect(firstCall?.hasEnded == false)
    #expect(center.roomId == "!r")
    second.cancelReplace()
    #expect(second.replaceCallPrompt == nil)
    #expect(center.call === firstCall)
    await second.open(title: "Other")
    await second.confirmReplace()
    #expect(firstCall?.hasEnded == true)
    #expect(center.roomId == "!other")
    #expect(first.activeCall == nil)
    #expect(second.activeCall != nil)
  }

  @Test func twoConcurrentStartsLeaveOneActiveCall() async {
    let center = CallCenter()
    let existing = PausingSession()
    let current = ActiveCall(session: existing, title: "Current")
    await center.start(current, roomId: "!old", system: nil)
    let sessionA = PausingSession()
    sessionA.holdEnd = false
    let sessionB = PausingSession()
    sessionB.holdEnd = false
    let callA = ActiveCall(session: sessionA, title: "A")
    let callB = ActiveCall(session: sessionB, title: "B")
    async let startA: Void = center.start(callA, roomId: "!a", system: nil)
    async let startB: Void = center.start(callB, roomId: "!b", system: nil)
    await existing.waitUntilEnding()
    #expect(center.call == nil)
    #expect(!sessionA.ended)
    #expect(!sessionB.ended)
    existing.releaseEnd()
    await startA
    await startB
    let active = center.call
    #expect(active === callA || active === callB)
    #expect(existing.ended)
    if active === callA {
      #expect(!sessionA.ended)
      #expect(sessionB.ended)
    } else {
      #expect(sessionA.ended)
      #expect(!sessionB.ended)
    }
  }

  @Test func aLateHangupOfThePreviousCallLeavesTheNextOne() async {
    let center = CallCenter()
    let sessionA = PausingSession()
    sessionA.holdEnd = false
    sessionA.holdReceive = true
    let callA = ActiveCall(session: sessionA, title: "A")
    await center.start(callA, roomId: "!a", system: nil)
    async let hangup: Void = center.fromWidget(hangUpMessage, callId: callA.id)
    await sessionA.waitUntilReceiving()
    let sessionB = PausingSession()
    sessionB.holdEnd = false
    let callB = ActiveCall(session: sessionB, title: "B")
    await center.start(callB, roomId: "!b", system: nil)
    #expect(center.call === callB)
    #expect(sessionA.ended)
    sessionA.releaseReceive()
    await hangup
    #expect(center.call === callB)
    #expect(!sessionB.ended)
    await center.fromWidget(hangUpMessage, callId: callA.id)
    #expect(center.call === callB)
    #expect(!sessionB.ended)
  }

  @Test func endingClearsTheCallAndTheMinimizedState() async {
    let center = CallCenter()
    let room = RoomCallViewModel(roomId: "!r", repository: FakeCalls(), center: center)
    await room.load()
    await room.open(title: "Room")
    center.minimize()
    await center.end()
    #expect(center.call == nil)
    #expect(!center.isMinimized)
    #expect(room.activeCall == nil)
  }

  @Test func minimizingWithoutACallDoesNothing() {
    let center = CallCenter()
    center.minimize()
    #expect(!center.isMinimized)
  }

  @Test(arguments: [false, true])
  func aSystemAnswerSkipsTheLobbyWithTheRingsKind(isVoice: Bool) async {
    let center = CallCenter()
    center.requestAnswer(roomId: "!r", isVoice: isVoice)
    let calls = FakeCalls()
    let system = FakeSystem()
    system.answer = UUID()
    let room = RoomCallViewModel(
      roomId: "!r", repository: calls, system: system, center: center)
    await room.load()
    await room.joinIfAnswered(title: "Room")
    #expect(
      await calls.presentations
        == [CallPresentation(skipLobby: isVoice ? nil : true, isVoice: isVoice)])
  }

  @Test(arguments: [false, true])
  func aTapOnARingNotificationSaysNothingAboutTheLobby(isVoice: Bool) async {
    let center = CallCenter()
    center.requestAnswer(roomId: "!r", isVoice: isVoice)
    let calls = FakeCalls()
    let room = RoomCallViewModel(
      roomId: "!r", repository: calls, system: FakeSystem(), center: center)
    await room.load()
    await room.joinIfAnswered(title: "Room")
    #expect(await calls.presentations == [CallPresentation(isVoice: isVoice)])
  }

  @Test(arguments: [false, true])
  func aRingOfUnknownKindKeepsTheLobby(isAnsweredBySystem: Bool) async {
    let center = CallCenter()
    center.requestAnswer(roomId: "!r", isVoice: nil)
    let calls = FakeCalls()
    let system = FakeSystem()
    system.answer = isAnsweredBySystem ? UUID() : nil
    let room = RoomCallViewModel(
      roomId: "!r", repository: calls, system: system, center: center)
    await room.load()
    await room.joinIfAnswered(title: "Room")
    #expect(await calls.presentations == [CallPresentation(skipLobby: false)])
  }

  @Test(arguments: [false, true])
  func theCallButtonAsksForTheLobbyOnlyForARunningCallOfUnknownKind(isCallRunning: Bool) async {
    let calls = FakeCalls(states: isCallRunning ? [Self.active] : [])
    let room = RoomCallViewModel(roomId: "!r", repository: calls, center: CallCenter())
    await room.load()
    await room.watch()
    await room.open(title: "Room")
    #expect(
      await calls.presentations == [CallPresentation(skipLobby: isCallRunning ? false : nil)])
  }

  @Test func aCallBackSaysNothingAboutTheLobby() async {
    let center = CallCenter()
    center.requestCallBack(roomId: "!r")
    let calls = FakeCalls()
    let room = RoomCallViewModel(roomId: "!r", repository: calls, center: center)
    await room.load()
    await room.joinIfAnswered(title: "Room")
    #expect(await calls.presentations == [CallPresentation()])
  }

  @Test func theCallTakesTheAppsThemeAndTextSize() async {
    let calls = FakeCalls()
    let room = RoomCallViewModel(roomId: "!r", repository: calls, center: CallCenter())
    room.colorScheme = .light
    room.textSize = CallTextSize(.xxxLarge)
    await room.load()
    await room.open(title: "Room")
    #expect(await calls.presentations == [CallPresentation(colorScheme: .light, fontScale: 1.35)])
  }

  @Test func anAnsweredRingJoinsTheCallWhenItsRoomOpens() async {
    let center = CallCenter()
    center.pendingJoinRoomId = "!r"
    let calls = FakeCalls()
    let room = RoomCallViewModel(roomId: "!r", repository: calls, center: center)
    await room.load()
    await room.joinIfAnswered(title: "Room")
    #expect(await calls.opened == [.join])
    #expect(room.activeCall != nil)
    #expect(center.pendingJoinRoomId == nil)
  }

  @Test func anotherRoomDoesNotTakeTheAnsweredRing() async {
    let center = CallCenter()
    center.pendingJoinRoomId = "!other"
    let calls = FakeCalls()
    let room = RoomCallViewModel(roomId: "!r", repository: calls, center: center)
    await room.load()
    await room.joinIfAnswered(title: "Room")
    #expect(await calls.opened.isEmpty)
    #expect(center.pendingJoinRoomId == "!other")
  }

  @Test func aCallThatEndsStopsIncomingRinging() async {
    let system = FakeSystem()
    let live = RoomCallState(isActive: true, participants: ["@caller:a"])
    let room = RoomCallViewModel(
      roomId: "!r", repository: FakeCalls(states: [live, .idle]), system: system,
      center: CallCenter())
    await room.watch()
    #expect(system.events == ["endIncoming !r"])
  }

  @Test func anIdleStateBeforeAnyCallLeavesTheRingGoing() async {
    let system = FakeSystem()
    let room = RoomCallViewModel(
      roomId: "!r", repository: FakeCalls(states: [.idle]), system: system, center: CallCenter())
    await room.watch()
    #expect(system.events.isEmpty)
  }

  @Test func anAnsweredRingWaitsWhileCallsAreUnavailable() async {
    let center = CallCenter()
    center.pendingJoinRoomId = "!r"
    let room = RoomCallViewModel(
      roomId: "!r", repository: FakeCalls(available: false), center: center)
    await room.load()
    await room.joinIfAnswered(title: "Room")
    #expect(room.activeCall == nil)
    #expect(center.pendingJoinRoomId == "!r")
  }
}

private final class PausingSession: CallWidgetSession, @unchecked Sendable {
  let url = URL(string: "https://call.example.org/room")!
  let userId = "@me:example.org"
  let widgetId: String? = nil
  var holdEnd = true
  var holdReceive = false
  private let endEntered = PauseSignal()
  private let endRelease = PauseGate()
  private let receiveEntered = PauseSignal()
  private let receiveRelease = PauseGate()
  private let lock = NSLock()
  private var didEnd = false

  var ended: Bool {
    lock.lock()
    defer { lock.unlock() }
    return didEnd
  }

  func messagesToWidget() async -> AsyncStream<String> { AsyncStream { $0.finish() } }

  func receiveFromWidget(_ message: String) async {
    guard holdReceive else { return }
    receiveEntered.fire()
    await receiveRelease.wait()
  }

  func end() async {
    markEnded()
    endEntered.fire()
    if holdEnd { await endRelease.wait() }
  }

  private func markEnded() {
    lock.lock()
    didEnd = true
    lock.unlock()
  }

  func waitUntilEnding() async { await endEntered.wait() }

  func releaseEnd() { endRelease.open() }

  func waitUntilReceiving() async { await receiveEntered.wait() }

  func releaseReceive() { receiveRelease.open() }
}

private final class PauseSignal: @unchecked Sendable {
  private let fired = OSAllocatedUnfairLock(initialState: false)

  func fire() {
    fired.withLock { $0 = true }
  }

  func wait(sourceLocation: SourceLocation = #_sourceLocation) async {
    await waitUntil(sourceLocation: sourceLocation) { fired.withLock { $0 } }
  }
}

private final class PauseGate: @unchecked Sendable {
  private let opened = OSAllocatedUnfairLock(initialState: false)

  func wait(sourceLocation: SourceLocation = #_sourceLocation) async {
    await waitUntil(ignoringCancellation: true, sourceLocation: sourceLocation) {
      opened.withLock { $0 }
    }
  }

  func open() {
    opened.withLock { $0 = true }
  }
}
