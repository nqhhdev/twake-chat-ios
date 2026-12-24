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
    private(set) var isPlaying = false
    private(set) var isStopped = false
    func play() { isPlaying = true }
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
    private(set) var player: VoiceMessagePlayer!

    init() {
      audio = AudioSessionCoordinator(session: session)
      player = VoiceMessagePlayer(audio: audio, notifications: notifications) { [unowned self] _ in
        let playback = Playback()
        playbacks.append(playback)
        return playback
      }
    }

    @discardableResult
    func play(_ id: String, in room: String = "!a") async -> Bool {
      await player.toggle(id, in: room, rate: 1) {
        DownloadedMedia(url: URL(filePath: "/dev/null"))
      }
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

    harness.player.stop(roomId: "!b")
    #expect(harness.player.isPlaying)
    harness.player.stop(roomId: "!a")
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

    let played = await harness.player.toggle("one", in: "!a", rate: 1) {
      audio.holdCall()
      return DownloadedMedia(url: URL(filePath: "/dev/null"))
    }

    #expect(!played)
    #expect(!harness.player.isPlaying)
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
