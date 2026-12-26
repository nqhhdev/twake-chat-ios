import AVFoundation
import Domain
import RoomTestSupport
import Testing
import UIKit

@testable import Room

@MainActor
struct VoicePlayOnTests {
  private final class Playback: VoicePlayback {
    var currentTime: TimeInterval = 0
    var duration: TimeInterval = 10
    var rate: Float = 1
    var onFinished: (@MainActor () -> Void)?
    var onFailed: (@MainActor () -> Void)?
    private(set) var isPlaying = false
    func play() -> Bool {
      isPlaying = true
      return true
    }
    func pause() { isPlaying = false }
    func stop() { isPlaying = false }
  }

  private final class Screen: NowPlayingPresenting {
    private(set) var info: NowPlayingInfo?
    private(set) var command: (@MainActor (NowPlayingCommand) -> Void)?

    func show(_ info: NowPlayingInfo, onCommand: @escaping @MainActor (NowPlayingCommand) -> Void) {
      self.info = info
      command = onCommand
    }

    func clear() {
      info = nil
      command = nil
    }
  }

  @MainActor
  private final class Assertions: BackgroundAssertions {
    private(set) var openCount = 0
    private(set) var beginCount = 0
    private var expiry: (@MainActor @Sendable () async -> Void)?

    func begin(_ name: String) -> @MainActor @Sendable () -> Void {
      openCount += 1
      beginCount += 1
      return { self.openCount -= 1 }
    }

    func begin(
      _ name: String, expired: @escaping @MainActor @Sendable () async -> Void
    ) -> @MainActor @Sendable () -> Void {
      expiry = expired
      return begin(name)
    }

    func expire() async { await expiry?() }
  }

  @MainActor
  private final class HeldDownload {
    private var waiting: CheckedContinuation<Void, Never>?
    private var count = 0

    func load() async -> DownloadedMedia? {
      count += 1
      if count == 2 { await withCheckedContinuation { waiting = $0 } }
      return DownloadedMedia(url: URL(filePath: "/dev/null"))
    }

    func isHeld() async {
      while waiting == nil { await Task.yield() }
    }

    func finish() { waiting?.resume() }
  }

  @MainActor
  private final class Harness {
    let session = FakeAudioSession(category: .ambient)
    let audio: AudioSessionCoordinator
    let notifications = NotificationCenter()
    let screen = Screen()
    private(set) var playbacks: [Playback] = []
    private(set) var announcements: [String] = []
    private(set) var player: VoiceMessagePlayer!
    var playsOn = true
    let clock = TestClock()
    let assertions = Assertions()

    init(hidden: Bool = false) {
      audio = AudioSessionCoordinator(session: session)
      player = VoiceMessagePlayer(audio: audio, notifications: notifications, clock: clock) {
        [unowned self] _ in
        let playback = Playback()
        playbacks.append(playback)
        return playback
      }
      player.nowPlaying = screen
      player.background = assertions
      player.hidesDetails = { hidden }
      player.announce = { [unowned self] in announcements.append($0) }
    }

    func track(_ ids: [String], load: (@MainActor () async -> DownloadedMedia?)? = nil)
      -> VoiceTrack
    {
      let rest = Array(ids.dropFirst())
      return VoiceTrack(
        id: ids[0], roomId: "!a", senderName: "Alice", roomName: "Team",
        load: load ?? { DownloadedMedia(url: URL(filePath: "/dev/null")) },
        playsOn: { self.playsOn },
        next: { isPlayed in
          let left = rest.drop(while: isPlayed)
          return left.isEmpty ? nil : self.track(Array(left), load: load)
        })
    }

    func play(_ ids: [String]) async {
      _ = await player.toggle(track(ids), rate: 1)
      await player.describing?.value
    }

    func finish() async {
      playbacks.last?.onFinished?()
      await player.advancing?.value
      await player.describing?.value
    }
  }

  @Test func theNextUnplayedMessageStartsAndTheLastOneEndsPlayback() async {
    let harness = Harness()
    harness.player.history.insert("b")
    await harness.play(["a", "b", "c"])

    await harness.finish()
    #expect(harness.player.messageId == "c")
    #expect(harness.player.isPlaying)
    #expect(harness.session.isActive)
    #expect(harness.announcements.count == 1)

    await harness.finish()
    #expect(harness.player.messageId == nil)
    #expect(harness.screen.info == nil)
    #expect(harness.screen.command == nil)
    #expect(!harness.session.isActive)
    #expect(harness.session.category == .ambient)
  }

  @Test(arguments: [true, false])
  func theAnnouncementNamesNobodyWhileTheAppIsLocked(isLocked: Bool) async {
    let harness = Harness()
    harness.player.isAppLocked = { isLocked }
    await harness.play(["a", "b"])

    await harness.finish()

    #expect(harness.announcements.count == 1)
    #expect(harness.announcements.first?.contains("Alice") == !isLocked)
  }

  @Test func nothingFollowsWhenTheSettingIsOff() async {
    let harness = Harness()
    harness.playsOn = false
    await harness.play(["a", "b"])

    await harness.finish()

    #expect(harness.playbacks.count == 1)
    #expect(harness.screen.info == nil)
    #expect(!harness.session.isActive)
  }

  @Test func leavingTheRoomKeepsItPlayingAndDropsAPausedOne() async {
    let harness = Harness()
    await harness.play(["a"])

    harness.player.leftRoom("!a")
    #expect(harness.player.isPlaying)

    harness.player.pause()
    harness.player.leftRoom("!b")
    #expect(harness.player.messageId == "a")
    harness.player.leftRoom("!a")
    #expect(harness.player.messageId == nil)
    #expect(harness.screen.info == nil)
  }

  @Test func theLockScreenPausesPlaysSeeksAndSkips() async {
    let harness = Harness()
    await harness.play(["a", "b"])
    #expect(harness.screen.info?.canSkip == true)

    harness.screen.command?(.toggle)
    #expect(!harness.player.isPlaying)
    #expect(harness.screen.info?.rate == 0)

    harness.screen.command?(.play)
    harness.screen.command?(.seek(5))
    #expect(harness.player.isPlaying)
    #expect(harness.player.progress == 0.5)
    #expect(harness.screen.info?.elapsed == 5)

    harness.screen.command?(.next)
    await harness.player.advancing?.value
    #expect(harness.player.messageId == "b")
    #expect(harness.player.isPlaying)
  }

  @Test func theLockScreenNamesTheSenderAndTheChat() async {
    let harness = Harness()
    await harness.play(["a"])

    #expect(harness.screen.info?.title == "Alice")
    #expect(harness.screen.info?.subtitle == "Team")
  }

  @Test func theLockScreenNamesNobodyWhenDetailsAreHidden() async {
    let harness = Harness(hidden: true)
    await harness.play(["a"])

    #expect(harness.screen.info?.title == "Voice message")
    #expect(harness.screen.info?.subtitle == nil)
    #expect(harness.screen.info?.picture == nil)
  }

  @Test(arguments: [true, false])
  func aCallOrAnInterruptionPausesAndNothingStartsAgain(isCall: Bool) async {
    let harness = Harness()
    await harness.play(["a", "b"])

    if isCall {
      harness.audio.configureSystemCall(video: false)
    } else {
      harness.notifications.post(
        name: AVAudioSession.interruptionNotification, object: nil,
        userInfo: [
          AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue
        ])
    }

    #expect(!harness.player.isPlaying)
    await harness.finish()
    #expect(harness.playbacks.count == 1)
    if isCall {
      harness.screen.command?(.play)
      #expect(!harness.player.isPlaying)
    }
  }

  enum Cause: CaseIterable {
    case call, interruption, unplug, backgroundTimeExpired
  }

  @Test(arguments: Cause.allCases)
  func nothingStartsWhenItsDownloadIsOvertaken(cause: Cause) async {
    let harness = Harness()
    let download = HeldDownload()
    _ = await harness.player.toggle(harness.track(["a", "b"], load: download.load), rate: 1)
    harness.playbacks.last?.onFinished?()
    let advancing = harness.player.advancing
    await download.isHeld()

    switch cause {
    case .call:
      harness.audio.configureSystemCall(video: false)
    case .interruption:
      harness.notifications.post(
        name: AVAudioSession.interruptionNotification, object: nil,
        userInfo: [
          AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue
        ])
    case .unplug:
      harness.notifications.post(
        name: AVAudioSession.routeChangeNotification, object: nil,
        userInfo: [
          AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason
            .oldDeviceUnavailable.rawValue
        ])
    case .backgroundTimeExpired:
      await harness.assertions.expire()
    }
    download.finish()
    await advancing?.value

    #expect(harness.playbacks.count == 1)
    #expect(!harness.player.isActive)
    #expect(harness.screen.info == nil)
    #expect(harness.assertions.openCount == 0)
  }

  private func chain(_ harness: Harness, answers: [String: VoicePlayability], ids: [String])
    -> VoiceTrack
  {
    var track = harness.track([ids[0]])
    track.canStillPlay = { answers[ids[0]] ?? .playable }
    track.next = { isPlayed in
      let left = ids.dropFirst().drop(while: isPlayed)
      return left.first.map { id in
        var following = harness.track([id])
        following.canStillPlay = { answers[id] ?? .playable }
        return following
      }
    }
    return track
  }

  @Test func aMessageThatIsGoneIsSkippedWithinTheSameBackgroundTime() async {
    let harness = Harness()
    let track = chain(harness, answers: ["b": .gone], ids: ["a", "b", "c"])
    _ = await harness.player.toggle(track, rate: 1)
    let begun = harness.assertions.beginCount

    await harness.finish()

    #expect(harness.player.messageId == "c")
    #expect(harness.player.isPlaying)
    #expect(harness.assertions.beginCount == begun + 1)
    #expect(harness.assertions.openCount == 0)
  }

  @Test func aMessageThatCannotBeCheckedEndsPlayback() async {
    let harness = Harness()
    let track = chain(harness, answers: ["b": .unreadable], ids: ["a", "b", "c"])
    _ = await harness.player.toggle(track, rate: 1)

    await harness.finish()

    #expect(harness.playbacks.count == 1)
    #expect(harness.screen.info == nil)
    #expect(harness.screen.command == nil)
  }

  @Test func theFirstDownloadStopsWhenItsBackgroundTimeExpires() async {
    let harness = Harness()
    var waiting: CheckedContinuation<Void, Never>?
    let track = harness.track(
      ["a"],
      load: {
        await withCheckedContinuation { waiting = $0 }
        return DownloadedMedia(url: URL(filePath: "/dev/null"))
      })
    let tapped = Task { await harness.player.toggle(track, rate: 1) }
    while waiting == nil { await Task.yield() }

    await harness.assertions.expire()
    waiting?.resume()
    _ = await tapped.value

    #expect(harness.playbacks.isEmpty)
    #expect(harness.player.loadingId == nil)
    #expect(harness.assertions.openCount == 0)
  }

  @Test(arguments: [true, false])
  func aDecodeErrorOrAMediaResetEndsPlayback(isDecodeError: Bool) async {
    let harness = Harness()
    await harness.play(["a", "b"])

    if isDecodeError {
      harness.playbacks.last?.onFailed?()
    } else {
      harness.notifications.post(
        name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
    }

    #expect(harness.player.messageId == nil)
    #expect(harness.screen.info == nil)
    #expect(harness.screen.command == nil)
    #expect(!harness.session.isActive)
  }

  @Test func aPausedMessageIsDroppedAfterAWhile() async {
    let harness = Harness()
    await harness.play(["a"])
    harness.player.pause()
    let expiring = harness.player.expiring
    while harness.clock.sleeperCount == 0 { await Task.yield() }

    harness.clock.advance(by: VoiceMessagePlayer.pausedLimit)
    await expiring?.value

    #expect(harness.player.messageId == nil)
    #expect(harness.screen.info == nil)
  }

  @Test func goingToTheBackgroundDropsOnlyAPausedMessage() async {
    let harness = Harness()
    await harness.play(["a"])
    let background = UIApplication.didEnterBackgroundNotification

    harness.notifications.post(name: background, object: nil)
    #expect(harness.player.isPlaying)

    harness.player.pause()
    harness.notifications.post(name: background, object: nil)
    #expect(harness.player.messageId == nil)
    #expect(harness.screen.info == nil)
  }

  @Test func turningAppLockOnTakesTheShownNamesAway() async {
    let harness = Harness()
    await harness.play(["a"])
    #expect(harness.screen.info?.title == "Alice")

    harness.player.hidesDetails = { true }
    harness.player.privacyChanged()

    #expect(harness.screen.info?.title == "Voice message")
    #expect(harness.screen.info?.subtitle == nil)
    await harness.player.describing?.value
    #expect(harness.screen.info?.title == "Voice message")
  }

  private func item(
    _ id: String, isOwn: Bool = false, body: TimelineMessage.Body = .audio(caption: nil),
    thread: String? = nil, isVoice: Bool = true
  ) -> TimelineItem {
    let message = TimelineMessage(
      eventId: id, senderId: "@a:x", senderName: "Alice", isOwn: isOwn, date: .distantPast,
      body: body, media: MediaReference(source: id), threadRootId: thread,
      voice: isVoice ? TimelineMessage.Voice(duration: 1, waveform: []) : nil)
    return TimelineItem(id: id, kind: .message(message), eventId: id)
  }

  private func next(
    after id: String, in items: [TimelineItem], thread: String? = nil, played: Set<String> = []
  ) -> String? {
    VoiceQueue.next(after: id, in: items, threadRootId: thread) { played.contains($0) }?.eventId
  }

  @Test func onlyAnUnplayedVoiceMessageOfSomeoneElseAfterTheCurrentOneFollows() {
    let items = [
      item("before"), item("a"), item("own", isOwn: true), item("played"),
      item("deleted", body: .redacted), item("locked", body: .unableToDecrypt(.unknown)),
      item("file", isVoice: false), item("reply", thread: "root"), item("b"),
    ]

    #expect(next(after: "a", in: items, played: ["played"]) == "b")
    #expect(next(after: "b", in: items) == nil)
    #expect(next(after: "missing", in: items) == nil)
  }

  @Test func aThreadFollowsOnlyItsOwnMessages() {
    let items = [
      item("root"), item("first", thread: "root"), item("main"), item("other", thread: "x"),
      item("second", thread: "root"),
    ]

    #expect(next(after: "root", in: items, thread: "root") == "first")
    #expect(next(after: "first", in: items) == "second")
  }
}
