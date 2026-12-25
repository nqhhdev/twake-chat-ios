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
    func messagesToWidget() async -> AsyncStream<String> { AsyncStream { $0.finish() } }
    func receiveFromWidget(_ message: String) async {}
    func end() async {}
  }

  private actor Calls: RoomCallRepository {
    let available: Bool
    let active: Bool
    private(set) var opened: [CallIntent] = []
    private(set) var presentations: [CallPresentation] = []

    init(available: Bool = true, active: Bool = false) {
      self.available = available
      self.active = active
    }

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

    func startFromSystem() {
      reporter.providerStarted(video: startedWithVideo.last ?? true)
    }

    func widget(_ data: String) async {
      guard let id = center.call?.id else { return }
      await center.fromWidget(
        #"{"api":"fromWidget","action":"io.element.device_mute","data":\#(data)}"#, callId: id)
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

  @Test func theCameraMovesAVoiceCallToTheVideoRouteOnce() async {
    let harness = await Harness()
    await harness.model.open(title: "Alice", isVoice: true)
    harness.startFromSystem()
    await harness.widget(#"{"audio_enabled":true,"video_enabled":false}"#)
    #expect(harness.session.mode == .voiceChat)
    await harness.widget(#"{"audio_enabled":true,"video_enabled":true}"#)
    #expect(harness.session.mode == .videoChat)
    #expect(harness.session.categoryOptions.contains(.defaultToSpeaker))
    let changes = harness.session.categoryChanges
    await harness.widget(#"{"audio_enabled":false,"video_enabled":true}"#)
    #expect(harness.session.categoryChanges == changes)
    await harness.center.end()
    #expect(harness.history.stored.map(\.hasVideo) == [false])
  }

  @Test func theCameraMovesAnAnsweredVoiceCallToTheVideoRoute() async throws {
    let harness = await Harness()
    try await harness.answerRing(isVoice: true)
    #expect(harness.session.mode == .voiceChat)
    await harness.widget(#"{"video_enabled":true}"#)
    #expect(harness.session.mode == .videoChat)
  }
}
