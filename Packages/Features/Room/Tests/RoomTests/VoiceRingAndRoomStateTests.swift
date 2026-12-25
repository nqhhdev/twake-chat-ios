import Domain
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct VoiceRingAndRoomStateTests {
  private final class Playback: VoicePlayback {
    var currentTime: TimeInterval = 0
    var duration: TimeInterval = 10
    var rate: Float = 1
    var onFinished: (@MainActor () -> Void)?
    var onFailed: (@MainActor () -> Void)?
    func play() -> Bool { true }
    func pause() {}
    func stop() {}
  }

  private final class Screen: NowPlayingPresenting {
    private(set) var command: (@MainActor (NowPlayingCommand) -> Void)?

    func show(_ info: NowPlayingInfo, onCommand: @escaping @MainActor (NowPlayingCommand) -> Void) {
      command = onCommand
    }

    func clear() { command = nil }
  }

  private func track(_ id: String) -> VoiceTrack {
    VoiceTrack(
      id: id, roomId: "!a", senderName: "Alice", roomName: "Team",
      load: { DownloadedMedia(url: URL(filePath: "/dev/null")) })
  }

  @Test(arguments: [String?.none, "@other:x"])
  func aShownRingPausesAndBlocksPlaying(account: String?) async {
    let audio = AudioSessionCoordinator(session: FakeAudioSession())
    let reporter = CallKitReporter(provider: FakeCallProvider(), audio: audio, clock: TestClock())
    let center = CallCenter(audio: audio, system: reporter)
    center.voicePlayer.makePlayback = { _ in Playback() }
    _ = await center.voicePlayer.toggle(track("a"), rate: 1)

    let ring = CallRing(
      roomId: "!b", eventId: "$ring", roomName: "Team", isVoice: false,
      expiresAt: Date().addingTimeInterval(60), accountUserId: account)
    #expect(await reporter.reportIncoming(ring) == .ringing)

    #expect(!center.voicePlayer.isPlaying)
    #expect(await center.voicePlayer.toggle(track("b"), rate: 1) == false)

    reporter.endIncoming(eventId: "$ring", as: .remoteEnded)
    #expect(await center.voicePlayer.toggle(track("b"), rate: 1))
    #expect(center.voicePlayer.isPlaying)
  }

  private func message(_ id: String) -> TimelineItem {
    let message = TimelineMessage(
      eventId: id, senderId: "@\(id):x", senderName: id, isOwn: false, date: .distantPast,
      body: .audio(caption: nil), media: MediaReference(source: id),
      voice: TimelineMessage.Voice(duration: 1, waveform: []))
    return TimelineItem(id: id, kind: .message(message), eventId: id)
  }

  @Test(arguments: [nil, "$b", "@$b:x"])
  func theNextMessageIsCheckedAfterTheChatIsLeft(forbidden: String?) async throws {
    let repository = FakeTimelineRepository()
    let room = RoomViewModel(
      roomId: "!a", roomName: "Team", repository: repository, media: FakeMediaRepository())
    let items = [message("$a"), message("$b")]
    room.state = .loaded(items)
    guard case .message(let first) = items[0].kind else { return }
    var playbacks: [Playback] = []
    let player = VoiceMessagePlayer(
      audio: AudioSessionCoordinator(session: FakeAudioSession()),
      notifications: NotificationCenter()
    ) { _ in
      playbacks.append(Playback())
      return playbacks[playbacks.count - 1]
    }
    _ = await player.toggle(room.voiceTrack(of: first, id: "$a"), rate: 1)

    room.leaveChat()
    if let forbidden { repository.forbidPlayback(forbidden) }
    playbacks.last?.onFinished?()
    await player.advancing?.value

    #expect(playbacks.count == (forbidden == nil ? 2 : 1))
    #expect(player.isPlaying == (forbidden == nil))
    #expect(repository.playbackChecks == ["$b"])
  }

  enum Next: CaseIterable {
    case downloadsAllowed, onDevice, notOnDevice, tapped
  }

  @Test(arguments: Next.allCases)
  func theNextMessageFollowsTheDownloadPolicy(next: Next) async {
    let dataSaver = DataSaver()
    if next != .downloadsAllowed { dataSaver.autoDownload = .never }
    let media = FakeMediaRepository()
    if next == .onDevice { media.keepOnDevice("$b") }
    let room = RoomViewModel(
      roomId: "!a", roomName: "Team", repository: FakeTimelineRepository(), media: media,
      dataSaver: dataSaver)
    room.state = .loaded([message("$a"), message("$b")])
    room.isOnScreen = true
    guard case .loaded(let items) = room.state, case .message(let first) = items[0].kind else {
      return
    }
    var playbacks: [Playback] = []
    let player = VoiceMessagePlayer(
      audio: AudioSessionCoordinator(session: FakeAudioSession()),
      notifications: NotificationCenter()
    ) { _ in
      playbacks.append(Playback())
      return playbacks[playbacks.count - 1]
    }
    let screen = Screen()
    player.nowPlaying = screen

    _ = await player.toggle(room.voiceTrack(of: first, id: "$a"), rate: 1)
    #expect(media.requestedSources == ["$a"])
    if next == .tapped {
      screen.command?(.next)
    } else {
      playbacks.last?.onFinished?()
    }
    await player.advancing?.value

    #expect(media.requestedSources == (next == .notOnDevice ? ["$a"] : ["$a", "$b"]))
    #expect(player.messageId == (next == .notOnDevice ? nil : "$b"))
  }

  @Test(arguments: [true, false])
  func theOpenChatAnswersFromItsOwnList(isDeleted: Bool) async {
    let repository = FakeTimelineRepository()
    let room = RoomViewModel(
      roomId: "!a", roomName: "Team", repository: repository, media: FakeMediaRepository())
    room.state = .loaded([message("$a"), message("$b")])
    room.isOnScreen = true
    guard case .loaded(let items) = room.state, case .message(let second) = items[1].kind else {
      return
    }
    let track = room.voiceTrack(of: second, id: "$b")
    if isDeleted { room.state = .loaded([message("$a")]) }

    #expect(await track.canStillPlay() == (isDeleted ? .gone : .playable))
    #expect(repository.playbackChecks.isEmpty)
  }
}
