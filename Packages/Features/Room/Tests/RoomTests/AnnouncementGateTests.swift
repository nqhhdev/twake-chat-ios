import AVFoundation
import Domain
import DomainTestSupport
import RoomTestSupport
import Testing
import UIKit

@testable import Room

@MainActor
struct AnnouncementGateTests {
  private final class Playback: VoicePlayback {
    var duration: TimeInterval = 1
    var currentTime: TimeInterval = 0
    var rate: Float = 1
    var onFinished: (@MainActor () -> Void)?
    var onFailed: (@MainActor () -> Void)?
    func play() -> Bool { true }
    func pause() {}
    func stop() {}
  }

  @MainActor
  private final class Chat {
    let audio = AudioSessionCoordinator(session: FakeAudioSession(category: .ambient))
    let player: VoiceMessagePlayer
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
    let speakers: AnnouncementSpeakers
    var isShowingActions = false
    private(set) var gate: AnnouncementGate!

    init(speakers: AnnouncementSpeakers = AnnouncementSpeakers()) {
      self.speakers = speakers
      player = VoiceMessagePlayer(audio: audio) { _ in Playback() }
      let root = UIViewController()
      let view = UIView()
      root.view.addSubview(view)
      window.rootViewController = root
      window.isHidden = false
      gate = AnnouncementGate(
        chat: "!a ", audio: audio, voicePlayer: player, speakers: speakers,
        isShowingActions: { [unowned self] in isShowingActions })
      gate.surface.view = view
      gate.isActive = true
      gate.join()
    }
  }

  @Test func anOpenChatMaySpeak() {
    let chat = Chat()

    #expect(chat.gate.canSpeak)
  }

  @Test func anInactiveAppIsQuiet() {
    let chat = Chat()
    chat.gate.isActive = false

    #expect(!chat.gate.canSpeak)
  }

  @Test func aLockedAppIsQuiet() {
    let chat = Chat()
    chat.gate.isLocked = true

    #expect(!chat.gate.canSpeak)
  }

  @Test func aCallKeepsItQuiet() {
    let chat = Chat()
    chat.audio.holdCall()

    #expect(!chat.gate.canSpeak)
  }

  @Test func recordingKeepsItQuiet() {
    let chat = Chat()
    #expect(chat.audio.beginRecording {})

    #expect(!chat.gate.canSpeak)
  }

  @Test func aPlayingVoiceMessageKeepsItQuiet() async {
    let chat = Chat()
    let track = VoiceTrack(
      id: "$v", roomId: "!a", senderName: "Alice", roomName: "Team",
      load: { DownloadedMedia(url: URL(filePath: "/dev/null")) }, playsOn: { false },
      next: { _ in nil })
    _ = await chat.player.toggle(track, rate: 1)

    #expect(!chat.gate.canSpeak)
  }

  @Test func theLiftedMessageActionsKeepItQuiet() {
    let chat = Chat()
    chat.isShowingActions = true

    #expect(!chat.gate.canSpeak)
  }

  @Test func somethingPresentedOverTheChatKeepsItQuiet() async {
    let chat = Chat()
    chat.window.rootViewController?.present(UIViewController(), animated: false)
    await waitUntil { chat.window.rootViewController?.presentedViewController != nil }

    #expect(!chat.gate.canSpeak)
  }

  @Test func aChatOutOfTheWindowIsQuiet() {
    let chat = Chat()
    chat.gate.surface.view?.removeFromSuperview()

    #expect(!chat.gate.canSpeak)
  }

  @Test func onlyOneOfTwoWindowsOnOneChatSpeaks() {
    let speakers = AnnouncementSpeakers()
    let first = Chat(speakers: speakers)
    let second = Chat(speakers: speakers)

    #expect(first.gate.canSpeak)
    #expect(!second.gate.canSpeak)

    first.gate.isActive = false
    #expect(second.gate.canSpeak)

    first.gate.isActive = true
    first.gate.leave()
    #expect(second.gate.canSpeak)
  }
}
