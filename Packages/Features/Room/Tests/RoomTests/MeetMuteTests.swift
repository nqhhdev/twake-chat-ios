import Domain
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct MeetMuteTests {
  private let provider: FakeCallProvider
  private let reporter: CallKitReporter
  private let center: CallCenter

  init() {
    provider = FakeCallProvider()
    let audio = AudioSessionCoordinator(session: FakeAudioSession())
    reporter = CallKitReporter(provider: provider, audio: audio, clock: TestClock())
    center = CallCenter(audio: audio, system: reporter, clock: TestClock())
  }

  private func startCall(meet: Bool = true) async -> ActiveCall {
    let link = URL(string: "https://meet.example.org/abc-defg-hij")!
    let call = ActiveCall(
      session: MeetCallSession(url: link, userId: "@me:example.org"), title: "Team",
      meetBase: meet ? URL(string: "https://meet.example.org")! : nil)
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

  @Test func unmutingFromTheCallWindowUnmutesThePageAndTheSystem() async {
    let call = await startCall()
    reporter.providerMuted(true)
    call.microphoneCapture = .muted
    center.unmuteMicrophone()
    #expect(!center.microphoneMuted)
    #expect(!center.showsMutedMicrophone)
    #expect(microphoneMessages(call) == [false, true])
    _ = await provider.first { $0 == .muted(call.id, false) }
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
