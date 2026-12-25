import Domain
import Foundation
import RoomTestSupport
import Testing
import WebKit

@testable import Room

@MainActor
struct MeetMuteTests {
  private let base = URL(string: "https://meet.example.org")!
  private let provider: FakeCallProvider
  private let reporter: CallKitReporter
  private let center: CallCenter

  init() {
    provider = FakeCallProvider()
    let audio = AudioSessionCoordinator(session: FakeAudioSession())
    reporter = CallKitReporter(provider: provider, audio: audio, clock: TestClock())
    center = CallCenter(audio: audio, system: reporter, clock: TestClock())
  }

  private func makeCall(meet: Bool = true) -> ActiveCall {
    let link = base.appending(path: "abc-defg-hij")
    return ActiveCall(
      session: MeetCallSession(url: link, userId: "@me:example.org"), title: "Team",
      meetBase: meet ? base : nil)
  }

  private func startCall(meet: Bool = true) async -> ActiveCall {
    let call = makeCall(meet: meet)
    await center.start(call, roomId: "!a", system: reporter)
    return call
  }

  private func microphoneMessages(_ call: ActiveCall) -> [Bool] {
    call.postedToWidget.compactMap { CallWidgetAction.audioEnabled($0, api: "toWidget") }
  }

  @Test func aSystemMuteShowsOnlyOnceTheCaptureIsMuted() async {
    let call = await startCall()
    reporter.providerMuted(true)
    #expect(!center.showsMutedMicrophone)
    call.microphoneCapture = .muted
    #expect(center.showsMutedMicrophone)
    call.microphoneCapture = .active
    #expect(!center.showsMutedMicrophone)
  }

  @Test func anAcceptedUnmuteReachesThePageThroughTheSystem() async {
    let call = await startCall()
    reporter.providerMuted(true)
    call.microphoneCapture = .muted
    center.unmuteMicrophone()
    _ = await provider.first { $0 == .muted(call.id, false) }
    #expect(center.showsMutedMicrophone)
    #expect(microphoneMessages(call) == [false])
    reporter.providerMuted(false)
    #expect(!center.microphoneMuted)
    #expect(!center.showsMutedMicrophone)
    #expect(microphoneMessages(call) == [false, true])
  }

  @Test func aRefusedUnmuteLeavesThePageAndTheSystemMuted() async {
    let call = await startCall()
    reporter.providerMuted(true)
    call.microphoneCapture = .muted
    provider.muteRequestFails = true
    center.unmuteMicrophone()
    _ = await provider.first { $0 == .muted(call.id, false) }
    #expect(center.showsMutedMicrophone)
    #expect(microphoneMessages(call) == [false])
  }

  @Test func withoutASystemTheUnmuteReachesThePageDirectly() async {
    let center = CallCenter(audio: AudioSessionCoordinator(session: FakeAudioSession()))
    let call = makeCall()
    await center.start(call, roomId: "!a", system: nil)
    center.setMicrophoneMuted(true)
    call.microphoneCapture = .muted
    center.unmuteMicrophone()
    #expect(!center.microphoneMuted)
    #expect(microphoneMessages(call) == [false, true])
  }

  @Test func aMuteIsAnnouncedOnce() async {
    let call = await startCall()
    reporter.providerMuted(true)
    #expect(!center.takeMuteAnnouncement())
    call.microphoneCapture = .muted
    #expect(center.takeMuteAnnouncement())
    #expect(!center.takeMuteAnnouncement())
    call.microphoneCapture = .active
    call.microphoneCapture = .muted
    #expect(!center.takeMuteAnnouncement())
    reporter.providerMuted(false)
    reporter.providerMuted(true)
    #expect(center.takeMuteAnnouncement())
  }

  @Test func thePageCaptureStateIsFollowedUntilThePageIsReleased() async {
    let call = await startCall()
    let webView = CapturingWebView(frame: .zero, configuration: WKWebViewConfiguration())
    let coordinator = MeetWebView.Coordinator(
      call: call, base: base, center: center, state: MeetPageState(room: call.url, base: base),
      openOutside: { _ in })
    coordinator.attach(webView)
    webView.capture = .muted
    #expect(call.microphoneCapture == .muted)
    webView.capture = .active
    #expect(call.microphoneCapture == .active)
    coordinator.stop()
    #expect(call.microphoneCapture == MeetMicrophone.Capture.none)
    webView.capture = .muted
    #expect(call.microphoneCapture == MeetMicrophone.Capture.none)
  }

  @Test func anElementCallIsLeftAlone() async {
    let call = await startCall(meet: false)
    reporter.providerMuted(true)
    call.microphoneCapture = .muted
    center.unmuteMicrophone()
    #expect(!center.showsMutedMicrophone)
    #expect(center.microphoneMuted)
  }
}

private final class CapturingWebView: WKWebView {
  var capture = WKMediaCaptureState.none {
    willSet { willChangeValue(forKey: "microphoneCaptureState") }
    didSet { didChangeValue(forKey: "microphoneCaptureState") }
  }

  override var microphoneCaptureState: WKMediaCaptureState { capture }
}
