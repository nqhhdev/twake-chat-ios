import Domain
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct CallWidgetMuteTests {
  nonisolated private static let widgetId = "widget-527"

  private final class Session: CallWidgetSession, @unchecked Sendable {
    let url = URL(string: "https://call.example.org/room")!
    let userId = "@me:example.org"
    let widgetId: String? = CallWidgetMuteTests.widgetId
    let (declines, decline) = AsyncStream<Void>.makeStream()
    func messagesToWidget() async -> AsyncStream<String> { AsyncStream { $0.finish() } }
    func receiveFromWidget(_ message: String) async {}
    func peerDecline() async -> AsyncStream<Void> { declines }
    func end() async { decline.finish() }
  }

  @MainActor
  private final class Harness {
    let provider = FakeCallProvider()
    let clock = TestClock()
    let reporter: CallKitReporter
    let center: CallCenter
    let session = Session()
    let call: ActiveCall
    var muteReports: [Bool] = []

    init() {
      call = ActiveCall(session: session, title: "Team")
      let audio = AudioSessionCoordinator(session: FakeAudioSession())
      reporter = CallKitReporter(provider: provider, audio: audio, clock: clock)
      center = CallCenter(audio: audio, system: reporter, clock: clock)
    }

    func start() async {
      await center.start(call, roomId: "!a", system: reporter)
    }

    func join() async {
      await send(#"{"api":"fromWidget","action":"io.element.join","data":{}}"#)
    }

    func widgetReports(audioEnabled: Bool) async {
      await send(
        #"{"api":"fromWidget","action":"io.element.device_mute","data":{"audio_enabled":\#(audioEnabled)}}"#
      )
    }

    func answerLastMessage(with response: [String: Any]) async throws {
      var object = try #require(Self.object(call.postedToWidget.last ?? ""))
      object["response"] = response
      let data = try JSONSerialization.data(withJSONObject: object)
      await send(String(decoding: data, as: UTF8.self))
    }

    func send(_ message: String) async {
      await center.fromWidget(message, callId: call.id)
    }

    var mutes: [Bool] {
      call.postedToWidget.compactMap { CallWidgetAction.audioEnabled($0, api: "toWidget") }
    }

    static func object(_ message: String) -> [String: Any]? {
      (try? JSONSerialization.jsonObject(with: Data(message.utf8))) as? [String: Any]
    }
  }

  private static func isAccepted(_ message: String, by widget: String) -> Bool {
    guard let object = Harness.object(message), let action = object["action"] as? String,
      let requestId = object["requestId"] as? String, let widgetId = object["widgetId"] as? String
    else { return false }
    return !action.isEmpty && !requestId.isEmpty && widgetId == widget
      && object["api"] as? String == "toWidget"
  }

  @Test func theWidgetAcceptsTheMuteAndTheHangUp() {
    let mute = CallWidgetAction.deviceMute(audioEnabled: false, widgetId: Self.widgetId)
    let hangUp = CallWidgetAction.hangUp(widgetId: Self.widgetId)
    #expect(Self.isAccepted(mute, by: Self.widgetId))
    #expect(Self.isAccepted(hangUp, by: Self.widgetId))
  }

  @Test func theCallSendsItsOwnWidgetId() async {
    let harness = Harness()
    await harness.start()

    harness.center.setMicrophoneMuted(true)

    #expect(harness.call.postedToWidget.allSatisfy { Self.isAccepted($0, by: Self.widgetId) })
    #expect(harness.call.postedToWidget.count == 1)
    await harness.center.end()
  }

  @Test func aMuteBeforeTheJoinIsSentAgainAfterIt() async {
    let harness = Harness()
    await harness.start()
    harness.center.setMicrophoneMuted(true)

    await harness.widgetReports(audioEnabled: true)
    #expect(harness.center.microphoneMuted)
    await harness.join()

    #expect(harness.mutes == [false, false])
    #expect(harness.center.microphoneMuted)
    await harness.center.end()
  }

  @Test func aSystemMuteBeforeTheCallStartsIsNotLost() async {
    let harness = Harness()
    harness.reporter.providerMuted(true)

    await harness.start()
    await harness.join()

    #expect(harness.center.microphoneMuted)
    #expect(harness.mutes.last == false)
    await harness.center.end()
  }

  @Test func aConfirmedMuteStays() async throws {
    let harness = Harness()
    await harness.start()
    await harness.join()
    harness.center.setMicrophoneMuted(true)

    try await harness.answerLastMessage(with: ["audio_enabled": false, "video_enabled": true])

    #expect(harness.center.muteCheck?.requestId == nil)
    #expect(harness.center.microphoneMuted)
    await harness.center.end()
  }

  @Test(arguments: [true, false])
  func aRefusedMuteIsNotShownAsMuted(isError: Bool) async throws {
    let harness = Harness()
    await harness.start()
    await harness.join()
    harness.center.setMicrophoneMuted(true)

    let response: [String: Any] =
      isError ? ["error": ["message": "no"]] : ["audio_enabled": true, "video_enabled": true]
    try await harness.answerLastMessage(with: response)

    #expect(!harness.center.microphoneMuted)
    await harness.center.end()
  }

  @Test func anUnansweredMuteIsNotShownAsMuted() async {
    let harness = Harness()
    await harness.start()
    await harness.join()
    harness.center.setMicrophoneMuted(true)

    let check = harness.center.muteCheck
    harness.clock.advance(by: CallCenter.muteAnswerTime)
    await check?.timeout.value

    #expect(!harness.center.microphoneMuted)
    await harness.center.end()
  }

  @Test func anActivationAfterARefusedMuteAsksForTheMuteAgain() async throws {
    let harness = Harness()
    await harness.start()
    await harness.join()
    harness.center.setMicrophoneMuted(true)
    try await harness.answerLastMessage(with: ["error": ["message": "no"]])
    #expect(!harness.center.microphoneMuted)
    await harness.widgetReports(audioEnabled: true)

    harness.provider.activateAudio()

    #expect(harness.mutes == [false, false])
    #expect(harness.center.microphoneMuted)
    await harness.center.end()
  }

  @Test func anActivationNeverUnmutesUnasked() async {
    let harness = Harness()
    await harness.start()
    await harness.join()

    harness.provider.activateAudio()

    #expect(harness.mutes.isEmpty)
    await harness.center.end()
  }

  @Test func theHangUpAfterADeclineCarriesTheWidgetId() async {
    let harness = Harness()
    await harness.start()

    harness.session.decline.yield()
    await harness.center.peerWatch?.value

    let hangUps = harness.call.postedToWidget.filter { $0.contains("im.vector.hangup") }
    #expect(hangUps.count == 1)
    #expect(hangUps.allSatisfy { Self.isAccepted($0, by: Self.widgetId) })
    await harness.center.end()
  }

  @Test func anEndFromTheSystemReleasesTheWebViewWithoutAnAnswer() async {
    let harness = Harness()
    var releases = 0
    await harness.start()
    harness.call.releaseMedia = { releases += 1 }

    harness.reporter.onEndedBySystem?(harness.call.id)
    await harness.center.systemEnd?.value

    #expect(releases == 1)
    #expect(harness.center.call == nil)
  }
}
