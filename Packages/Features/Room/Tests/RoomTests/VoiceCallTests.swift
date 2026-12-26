import AVFoundation
import Domain
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct VoiceCallTests {
  private final class Session: CallWidgetSession, @unchecked Sendable {
    let url = URL(string: "https://call.example.org/room")!
    let userId = "@me:example.org"
    let widgetId: String? = "call-widget"
    func messagesToWidget() async -> AsyncStream<String> { AsyncStream { $0.finish() } }
    func receiveFromWidget(_ message: String) async {}
    func end() async {}
  }

  private actor Calls: RoomCallRepository {
    let available: Bool
    let active: Bool
    let runningKind: Bool?
    private(set) var opened: [CallIntent] = []
    private(set) var presentations: [CallPresentation] = []

    init(available: Bool = true, active: Bool = false, runningKind: Bool? = nil) {
      self.available = available
      self.active = active
      self.runningKind = runningKind
    }

    func runningCallIsVoice(roomId: String) async -> Bool? { runningKind }

    func isAvailable() async -> Bool { available }

    func callStates(roomId: String) async -> AsyncStream<RoomCallState> {
      let active = active
      return AsyncStream { continuation in
        if active {
          continuation.yield(RoomCallState(isActive: true, participants: ["@bob:example.org"]))
        }
        continuation.finish()
      }
    }

    func availability() async -> CallAvailability {
      await isAvailable() ? .available : .unknown
    }

    func passiveAvailability() async -> CallAvailability { await availability() }

    func decline(roomId: String, notificationEventId: String) async {}

    func runningCallWindow(roomId: String) async -> RunningCallWindow? { nil }

    func participants(roomId: String, userIds: [String]) async -> [CallParticipant] {
      userIds.map { CallParticipant(id: $0) }
    }

    func incomingRingSignals(roomId: String, ringEventId: String) async -> IncomingRingWatch {
      IncomingRingWatch(signals: AsyncStream { $0.finish() }) {}
    }

    func open(roomId: String, intent: CallIntent, presentation: CallPresentation)
      async throws(RoomCallError) -> any CallWidgetSession
    {
      opened.append(intent)
      presentations.append(presentation)
      return Session()
    }
  }

  private final class History: CallHistoryStoring, @unchecked Sendable {
    private(set) var stored: [CallHistoryRecord] = []
    func records() -> [CallHistoryRecord] { stored }
    func remember(_ record: CallHistoryRecord) { stored.append(record) }
  }

  @MainActor
  private final class Harness {
    let provider = FakeCallProvider()
    let session = FakeAudioSession()
    let history = History()
    let calls: Calls
    let reporter: CallKitReporter
    let center: CallCenter
    let model: RoomCallViewModel

    init(calls: Calls = Calls()) async {
      let audio = AudioSessionCoordinator(session: session)
      reporter = CallKitReporter(provider: provider, audio: audio, clock: TestClock())
      center = CallCenter(audio: audio, system: reporter, history: history)
      self.calls = calls
      model = RoomCallViewModel(roomId: "!a", repository: calls, system: reporter, center: center)
      await model.load()
    }

    var startedWithVideo: [Bool] {
      provider.actions.compactMap {
        if case .start(_, let update) = $0 { update.hasVideo } else { nil }
      }
    }

    var updatedWithVideo: [Bool] {
      provider.actions.compactMap {
        if case .updated(_, let update) = $0 { update.hasVideo } else { nil }
      }
    }

    func startFromSystem() {
      reporter.providerStarted(video: startedWithVideo.last ?? true)
    }

    var posted: [String] { center.call?.postedToWidget ?? [] }

    func widget(_ data: String, action: String = "io.element.device_mute") async {
      guard let id = center.call?.id else { return }
      let head = #"{"api":"fromWidget","widgetId":"w1","action":"\#(action)""#
      await center.fromWidget(head + #","data":\#(data)}"#, callId: id)
    }

    func join() async {
      await widget("{}", action: "io.element.join")
    }

    func camera(_ enabled: Bool) async {
      await widget(#"{"audio_enabled":true,"video_enabled":\#(enabled)}"#)
    }

    var cameraOffCount: Int {
      posted.filter {
        $0.contains(#""video_enabled":false"#) && $0.contains(#""widgetId":"call-widget""#)
      }.count
    }

    func answerRing(isVoice: Bool) async throws {
      let ring = CallRing(
        roomId: "!a", eventId: "$ring", roomName: "Alice", isVoice: isVoice,
        expiresAt: Date().addingTimeInterval(60))
      #expect(await reporter.reportIncoming(ring) == .ringing)
      provider.answer(try #require(provider.incomingIds.last))
      center.requestAnswer(roomId: "!a", isVoice: isVoice)
      await model.joinIfAnswered(title: "Alice")
    }
  }

  @Test(arguments: [
    (false, false, false, []), (true, true, false, [CallHeaderButton.voice, .video]),
    (true, false, false, [.video]), (true, true, true, [.join]), (true, false, true, [.join]),
    (false, true, false, []),
  ])
  func theHeaderOffersTheCallsOfTheChat(
    available: Bool, isDirect: Bool, active: Bool, buttons: [CallHeaderButton]
  ) async {
    let harness = await Harness(calls: Calls(available: available, active: active))
    await harness.model.watch()
    #expect(harness.model.headerButtons(isDirect: isDirect) == buttons)
  }

  @Test func aVoiceCallStartsWithoutCameraOnTheEarpiece() async {
    let harness = await Harness()
    await harness.model.open(title: "Alice", isVoice: true)
    harness.startFromSystem()
    #expect(await harness.calls.opened == [.start])
    #expect(await harness.calls.presentations == [CallPresentation(isVoice: true)])
    #expect(harness.startedWithVideo == [false])
    #expect(harness.session.mode == .voiceChat)
    #expect(!harness.session.categoryOptions.contains(.defaultToSpeaker))
    await harness.center.end()
    #expect(harness.history.stored.map(\.hasVideo) == [false])
  }

  @Test func aVideoCallStartsOnTheSpeaker() async {
    let harness = await Harness()
    await harness.model.open(title: "Alice")
    harness.startFromSystem()
    #expect(harness.startedWithVideo == [true])
    #expect(harness.session.mode == .videoChat)
    await harness.center.end()
    #expect(harness.history.stored.map(\.hasVideo) == [true])
  }

  @Test(arguments: [false, true])
  func anAnsweredRingIsStoredWithItsKind(isVoice: Bool) async throws {
    let harness = await Harness()
    try await harness.answerRing(isVoice: isVoice)
    await harness.center.end()
    #expect(harness.history.stored.map(\.hasVideo) == [!isVoice])
  }

  @Test(arguments: [false, true])
  func aCallBackUsesTheKindOfTheCall(isVoice: Bool) async {
    let harness = await Harness()
    harness.center.requestCallBack(roomId: "!a", isVoice: isVoice)
    #expect(harness.center.isCallBack(roomId: "!a"))
    await harness.model.joinIfAnswered(title: "Alice")
    #expect(await harness.calls.opened == [.start])
    #expect(await harness.calls.presentations == [CallPresentation(isVoice: isVoice)])
    #expect(harness.startedWithVideo == [!isVoice])
  }

  private func voiceCallInTheLobby() async -> Harness {
    let harness = await Harness()
    await harness.model.open(title: "Alice", isVoice: true)
    harness.startFromSystem()
    await harness.camera(false)
    #expect(harness.cameraOffCount == 0)
    await harness.camera(true)
    #expect(harness.cameraOffCount == 1)
    return harness
  }

  @Test func aLostCameraOffIsSentAgainWithoutARouteChange() async {
    let harness = await voiceCallInTheLobby()
    let changes = harness.session.categoryChanges
    await harness.camera(true)
    #expect(harness.cameraOffCount == 2)
    #expect(harness.session.categoryChanges == changes)
    #expect(harness.session.mode == .voiceChat)
    await harness.camera(false)
    await harness.join()
    #expect(harness.cameraOffCount == 2)
  }

  @Test func aCameraOffStillUnconfirmedAtTheJoinIsSentOnceMore() async {
    let harness = await voiceCallInTheLobby()
    await harness.join()
    #expect(harness.cameraOffCount == 2)
    await harness.join()
    await harness.camera(true)
    #expect(harness.cameraOffCount == 2)
  }

  @Test func aRefusedCameraOffIsSentAgain() async {
    let harness = await voiceCallInTheLobby()
    await harness.center.fromWidget(
      #"{"api":"toWidget","widgetId":"w1","action":"io.element.device_mute","#
        + #""response":{"error":{"message":"refused"}}}"#,
      callId: harness.center.call?.id ?? UUID())
    #expect(harness.cameraOffCount == 1)
    await harness.camera(true)
    #expect(harness.cameraOffCount == 2)
    await harness.join()
    #expect(harness.cameraOffCount == 3)
  }

  @Test func aConfirmedCameraOffIsNeverSentAgain() async {
    let harness = await voiceCallInTheLobby()
    await harness.camera(false)
    await harness.camera(true)
    #expect(harness.session.mode == .videoChat)
    await harness.join()
    await harness.camera(true)
    #expect(harness.cameraOffCount == 1)
  }

  @Test func theCameraOffNamesTheCallsWidgetAndLeavesTheMuteCheckAlone() async throws {
    let harness = await voiceCallInTheLobby()
    harness.center.setMicrophoneMuted(true)
    await harness.join()
    let check = try #require(harness.center.muteCheck?.requestId)
    let sent = try harness.posted.map {
      try #require(try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
    }
    let cameraOffs = sent.filter { ($0["data"] as? [String: Any])?["video_enabled"] != nil }
    #expect(cameraOffs.count == 2)
    for message in cameraOffs {
      #expect(message["widgetId"] as? String == "call-widget")
      #expect((message["data"] as? [String: Any])?.keys.sorted() == ["video_enabled"])
    }
    let requestIds = cameraOffs.compactMap { $0["requestId"] as? String }
    #expect(Set(requestIds).count == 2)
    #expect(!requestIds.contains(check))
    var answer = try #require(cameraOffs.last)
    answer["response"] = ["audio_enabled": true, "video_enabled": false]
    let data = try JSONSerialization.data(withJSONObject: answer)
    await harness.center.fromWidget(
      String(decoding: data, as: UTF8.self), callId: harness.center.call?.id ?? UUID())
    #expect(harness.center.muteCheck?.requestId == check)
    #expect(harness.center.microphoneMuted)
  }

  @Test func aTappedVoiceRingTurnsTheLobbyCameraOff() async {
    let harness = await Harness()
    harness.center.requestAnswer(roomId: "!a", isVoice: true)
    await harness.model.joinIfAnswered(title: "Alice")
    await harness.camera(true)
    #expect(harness.cameraOffCount == 1)
  }

  @Test func aVideoCallLeavesTheCameraAlone() async {
    let harness = await Harness()
    await harness.model.open(title: "Alice")
    await harness.camera(true)
    #expect(harness.cameraOffCount == 0)
  }

  @Test func theCameraTurnedOnAfterTheJoinMovesTheRouteAndTheSystemCallOnce() async {
    let harness = await Harness()
    await harness.model.open(title: "Alice", isVoice: true)
    harness.startFromSystem()
    await harness.join()
    await harness.camera(true)
    #expect(harness.cameraOffCount == 0)
    #expect(harness.session.mode == .videoChat)
    #expect(harness.session.categoryOptions.contains(.defaultToSpeaker))
    #expect(harness.updatedWithVideo == [false, true])
    let changes = harness.session.categoryChanges
    await harness.camera(true)
    #expect(harness.session.categoryChanges == changes)
    #expect(harness.updatedWithVideo == [false, true])
    await harness.center.end()
    #expect(harness.history.stored.map(\.hasVideo) == [false])
  }

  @Test func theCameraMovesAnAnsweredVoiceCallToTheVideoRoute() async throws {
    let harness = await Harness()
    try await harness.answerRing(isVoice: true)
    #expect(harness.session.mode == .voiceChat)
    await harness.join()
    await harness.camera(true)
    #expect(harness.session.mode == .videoChat)
    #expect(harness.updatedWithVideo.last == true)
  }

  @Test func theCameraOfTheRunningCallDoesNotRouteAnAnsweredRing() async {
    let harness = await Harness()
    await harness.model.open(title: "Alice", isVoice: true)
    harness.startFromSystem()
    await harness.join()
    let ring = CallRing(
      roomId: "!b", eventId: "$other", roomName: "Bob", isVoice: true,
      expiresAt: Date().addingTimeInterval(60))
    #expect(await harness.reporter.reportIncoming(ring) == .ringing)
    harness.provider.answer(harness.provider.incomingIds.last ?? UUID())
    let changes = harness.session.categoryChanges
    await harness.camera(true)
    #expect(harness.session.categoryChanges == changes)
    #expect(harness.session.mode == .voiceChat)
  }

  @Test(arguments: [
    (Bool?.some(true), Bool?.none, false), (false, nil, true), (nil, Bool?.some(false), true),
  ])
  func joiningARunningCallFollowsItsKind(
    kind: Bool?, skipLobby: Bool?, hasVideo: Bool
  ) async {
    let harness = await Harness(calls: Calls(active: true, runningKind: kind))
    await harness.model.watch()
    await harness.model.open(title: "Alice")
    #expect(await harness.calls.opened == [.join])
    #expect(
      await harness.calls.presentations
        == [CallPresentation(skipLobby: skipLobby, isVoice: kind == true)])
    #expect(harness.startedWithVideo == [hasVideo])
  }
}
