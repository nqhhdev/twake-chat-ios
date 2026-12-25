import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import Testing
import WebKit

@testable import Room

private final class ReleasedSession: CallWidgetSession {
  let url = URL(string: "https://call.example.org/room")!
  let userId = "@me:example.org"
  let widgetId: String? = nil
  private let messages = AsyncStream<String>.makeStream()
  private let declines = AsyncStream<Void>.makeStream()

  func messagesToWidget() async -> AsyncStream<String> { messages.stream }
  func receiveFromWidget(_ message: String) async {}
  func peerDecline() async -> AsyncStream<Void> { declines.stream }
  func end() async {}

  func declineByPeer() { declines.continuation.yield(()) }
}

@MainActor
private final class EndingSystem: CallSystemReporting {
  var onEndedBySystem: (@MainActor (UUID) -> Void)?
  var onMicrophoneMuted: (@MainActor (Bool) -> Void)?
  var onOutputRoute: (@MainActor (CallOutputRoute) -> Void)?

  func reportStarted(_ id: UUID, roomId: String, title: String, hasVideo: Bool) async {}
  func reportConnected(_ id: UUID) {}
  func reportEnded(_ id: UUID) async {}
}

@MainActor
private final class Started {
  weak var session: ReleasedSession?
  weak var call: ActiveCall?

  var isReleased: Bool { session == nil && call == nil }
}

@MainActor
@Suite(.serialized)
struct CallReleaseTests {
  enum Ending: CaseIterable {
    case left, hungUpInTheWidget, endedBySystem, declinedByPeer, replaced
  }

  private let clock = TestClock()
  private let system = EndingSystem()

  private func start(_ center: CallCenter, answering: UUID? = nil) async -> Started {
    let started = Started()
    let session = ReleasedSession()
    let call = ActiveCall(session: session, title: "Alice")
    started.session = session
    started.call = call
    await center.start(call, roomId: "!room", system: system, answering: answering)
    return started
  }

  private func end(_ started: Started, of center: CallCenter, by ending: Ending) async throws {
    let id = try #require(center.call?.id)
    switch ending {
    case .left:
      await center.end()
    case .hungUpInTheWidget:
      await center.fromWidget(#"{"api":"fromWidget","action":"im.vector.hangup"}"#, callId: id)
    case .endedBySystem:
      system.onEndedBySystem?(id)
      await center.systemEnd?.value
    case .declinedByPeer:
      started.session?.declineByPeer()
      await waitUntil { center.declineNotice != nil }
      clock.advance(by: CallCenter.declinedNoticeTime)
      await waitUntil { center.systemEnd != nil }
      await center.systemEnd?.value
    case .replaced:
      _ = await start(center)
    }
  }

  @Test(arguments: Ending.allCases)
  func anEndedCallIsReleased(ending: Ending) async throws {
    let center = CallCenter(audio: .fake(), clock: clock)
    let started = await start(center)

    try await end(started, of: center, by: ending)

    await waitUntil { started.isReleased }
  }

  @Test func aCallThatFailsToStartIsReleased() async {
    let center = CallCenter(audio: .fake(), clock: clock)

    let started = await start(center, answering: UUID())

    #expect(center.call == nil)
    await waitUntil { started.isReleased }
  }

  @Test func aDismantledCallPageReleasesItsWebViewAndSession() async {
    weak var webView: WKWebView?
    weak var coordinator: ElementCallWebView.Coordinator?
    let started = Started()
    do {
      let session = ReleasedSession()
      let call = ActiveCall(session: session, title: "Alice")
      started.session = session
      started.call = call
      let page = ElementCallWebView(call: call, onMessage: { _ in })
      let owner = page.makeCoordinator()
      let view = WKWebView()
      owner.attach(view)
      webView = view
      coordinator = owner
      ElementCallWebView.dismantleUIView(view, coordinator: owner)
    }

    await waitUntil { webView == nil && coordinator == nil && started.isReleased }
  }
}
