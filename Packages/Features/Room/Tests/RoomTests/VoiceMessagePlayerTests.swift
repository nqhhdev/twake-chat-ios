import AVFoundation
import Domain
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct VoiceMessagePlayerTests {
  fileprivate final class Playback: VoicePlayback {
    var currentTime: TimeInterval = 0
    var duration: TimeInterval = 10
    var rate: Float = 1
    var onFinished: (@MainActor () -> Void)?
    var onFailed: (@MainActor () -> Void)?
    private(set) var isPlaying = false
    private(set) var isStopped = false
    var refusesToPlay = false
    func play() -> Bool {
      isPlaying = !refusesToPlay
      return isPlaying
    }
    func pause() { isPlaying = false }
    func stop() {
      isPlaying = false
      isStopped = true
    }
  }

  @MainActor
  fileprivate final class Harness {
    let session = FakeAudioSession(category: .ambient)
    let audio: AudioSessionCoordinator
    let notifications = NotificationCenter()
    private(set) var playbacks: [Playback] = []
    var refusesToPlay = false
    private(set) var player: VoiceMessagePlayer!

    init() {
      audio = AudioSessionCoordinator(session: session)
      player = VoiceMessagePlayer(audio: audio, notifications: notifications) { [unowned self] _ in
        let playback = Playback()
        playback.refusesToPlay = refusesToPlay
        playbacks.append(playback)
        return playback
      }
    }

    @discardableResult
    func play(_ id: String, in room: String = "!a") async -> Bool {
      let track = VoiceTrack(
        id: id, roomId: room, senderName: "Alice", roomName: "Team",
        load: { DownloadedMedia(url: URL(filePath: "/dev/null")) })
      return await player.toggle(track, rate: 1)
    }
  }

  @Test func startingASecondMessageStopsTheFirst() async {
    let harness = Harness()
    await harness.play("one")
    await harness.play("two")

    #expect(harness.playbacks.map(\.isStopped) == [true, false])
    #expect(harness.playbacks.last?.isPlaying == true)
    #expect(harness.player.messageId == "two")
    harness.player.stop()
    #expect(harness.session.category == .ambient)
    #expect(!harness.session.isActive)
  }

  @Test func tappingThePlayingMessagePausesAndResumesIt() async {
    let harness = Harness()
    await harness.play("one")
    await harness.play("one")
    #expect(!harness.player.isPlaying)
    #expect(!harness.session.isActive)

    await harness.play("one")
    #expect(harness.player.isPlaying)
    #expect(harness.playbacks.count == 1)
  }

  @Test func onlyLeavingItsRoomStopsIt() async {
    let harness = Harness()
    await harness.play("one", in: "!a")

    harness.player.leftRoom("!b")
    #expect(harness.player.isPlaying)
    harness.player.pause()
    harness.player.leftRoom("!a")
    #expect(!harness.player.isPlaying)
    #expect(harness.playbacks.last?.isStopped == true)
  }

  @Test func aCallRefusesAMessageAndLeavesTheSessionAlone() async {
    let harness = Harness()
    harness.audio.holdCall()
    harness.audio.configureSystemCall(video: true)

    #expect(await harness.play("one") == false)
    #expect(harness.playbacks.isEmpty)
    #expect(harness.session.category == .playAndRecord)
  }

  @Test func aCallPausesThePlayingMessage() async {
    let harness = Harness()
    await harness.play("one")

    harness.audio.configureSystemCall(video: true)

    #expect(!harness.player.isPlaying)
    #expect(harness.playbacks.last?.isPlaying == false)
    #expect(await harness.play("one") == false)
    #expect(harness.session.category == .playAndRecord)
  }

  @Test func aCallAnsweredWhileTheFileLoadsRefusesIt() async {
    let harness = Harness()
    let audio = harness.audio

    let track = VoiceTrack(
      id: "one", roomId: "!a", senderName: "Alice", roomName: "Team",
      load: {
        audio.holdCall()
        return DownloadedMedia(url: URL(filePath: "/dev/null"))
      })
    let played = await harness.player.toggle(track, rate: 1)

    #expect(!played)
    #expect(!harness.player.isPlaying)
  }

  @Test func aPlayerThatRefusesToPlayIsNotShownAsPlaying() async {
    let harness = Harness()
    harness.refusesToPlay = true

    #expect(await harness.play("one") == false)
    #expect(!harness.player.isPlaying)
    #expect(!harness.session.isActive)
    #expect(harness.session.category == .ambient)
  }

  @Test func tappingAnotherMessageDuringACallKeepsThePausedOne() async {
    let harness = Harness()
    await harness.play("one")
    harness.playbacks.last?.currentTime = 4
    harness.player.tick()
    harness.audio.configureSystemCall(video: false)

    #expect(await harness.play("two") == false)
    #expect(harness.player.messageId == "one")
    #expect(harness.player.progress == 0.4)
    #expect(harness.playbacks.map(\.isStopped) == [false])
  }

  @Test func anInterruptionPausesAndTheMessageStaysPaused() async {
    let harness = Harness()
    await harness.play("one")

    harness.post(.began)
    #expect(!harness.player.isPlaying)
    harness.post(.ended)
    #expect(!harness.player.isPlaying)
  }

  @Test func unpluggingTheHeadphonesPauses() async {
    let harness = Harness()
    await harness.play("one")

    harness.post(route: .newDeviceAvailable)
    #expect(harness.player.isPlaying)
    harness.post(route: .oldDeviceUnavailable)
    #expect(!harness.player.isPlaying)
    #expect(harness.playbacks.last?.isPlaying == false)
  }

  @Test func theEndOfAMessageReleasesTheSession() async {
    let harness = Harness()
    await harness.play("one")

    harness.playbacks.last?.onFinished?()

    #expect(!harness.player.isPlaying)
    #expect(!harness.session.isActive)
    #expect(harness.session.category == .ambient)
  }
}

extension VoiceMessagePlayerTests.Harness {
  fileprivate func post(_ type: AVAudioSession.InterruptionType) {
    notifications.post(
      name: AVAudioSession.interruptionNotification, object: nil,
      userInfo: [AVAudioSessionInterruptionTypeKey: type.rawValue])
  }

  fileprivate func post(route reason: AVAudioSession.RouteChangeReason) {
    notifications.post(
      name: AVAudioSession.routeChangeNotification, object: nil,
      userInfo: [AVAudioSessionRouteChangeReasonKey: reason.rawValue])
  }
}
