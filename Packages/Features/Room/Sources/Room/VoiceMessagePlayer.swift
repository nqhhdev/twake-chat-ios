import AVFoundation
import Domain
import Observation
import UIKit

@MainActor
protocol VoicePlayback: AnyObject {
  var currentTime: TimeInterval { get set }
  var duration: TimeInterval { get }
  var rate: Float { get set }
  var onFinished: (@MainActor () -> Void)? { get set }
  func play() -> Bool
  func pause()
  func stop()
}

private final class SystemVoicePlayback: NSObject, VoicePlayback, AVAudioPlayerDelegate {
  private let player: AVAudioPlayer
  var onFinished: (@MainActor () -> Void)?

  init(url: URL) throws {
    player = try AVAudioPlayer(contentsOf: url)
    super.init()
    player.enableRate = true
    player.delegate = self
  }

  var currentTime: TimeInterval {
    get { player.currentTime }
    set { player.currentTime = newValue }
  }
  var duration: TimeInterval { player.duration }
  var rate: Float {
    get { player.rate }
    set { player.rate = newValue }
  }

  func play() -> Bool { player.play() }
  func pause() { player.pause() }
  func stop() { player.stop() }

  nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
    Task { @MainActor [weak self] in self?.onFinished?() }
  }
}

@MainActor @Observable
public final class VoiceMessagePlayer: NSObject {
  private(set) var messageId: String?
  private(set) var loadingId: String?
  private(set) var isPlaying = false
  private(set) var progress: Double = 0
  private(set) var duration: TimeInterval = 0

  @ObservationIgnored public var nowPlaying: (any NowPlayingPresenting)?
  @ObservationIgnored public var history: any PlayedVoiceStore = SessionPlayedVoices()
  @ObservationIgnored public var hidesDetails: @MainActor () async -> Bool = { true }
  @ObservationIgnored public var background: (any BackgroundAssertions)?
  @ObservationIgnored var isRinging: @MainActor () -> Bool = { false }
  @ObservationIgnored var announce: @MainActor (String) -> Void = {
    UIAccessibility.post(notification: .announcement, argument: $0)
  }

  @ObservationIgnored private var roomId: String?
  @ObservationIgnored private var playback: (any VoicePlayback)?
  @ObservationIgnored private var file: DownloadedMedia?
  @ObservationIgnored private var track: VoiceTrack?
  @ObservationIgnored private var shown: (sender: String, room: String, picture: Data?)?
  @ObservationIgnored private(set) var advancing: Task<Void, Never>?
  @ObservationIgnored private(set) var describing: Task<Void, Never>?
  @ObservationIgnored private let audio: AudioSessionCoordinator
  @ObservationIgnored private let makePlayback: @MainActor (URL) throws -> any VoicePlayback

  init(
    audio: AudioSessionCoordinator, notifications: NotificationCenter = .default,
    makePlayback: @escaping @MainActor (URL) throws -> any VoicePlayback = {
      try SystemVoicePlayback(url: $0)
    }
  ) {
    self.audio = audio
    self.makePlayback = makePlayback
    super.init()
    notifications.addObserver(
      self, selector: #selector(interrupted), name: AVAudioSession.interruptionNotification,
      object: nil)
    notifications.addObserver(
      self, selector: #selector(routeChanged), name: AVAudioSession.routeChangeNotification,
      object: nil)
  }

  private var canStart: Bool { !audio.isInCall && !isRinging() }

  func toggle(_ track: VoiceTrack, rate: Float) async -> Bool {
    let id = track.id
    if messageId == id, playback != nil {
      if isPlaying {
        pause()
        return true
      }
      return resume(rate: rate)
    }
    guard loadingId != id else { return true }
    guard canStart else { return false }
    stop()
    loadingId = id
    roomId = track.roomId
    let loaded = await track.load()
    guard loadingId == id else { return true }
    loadingId = nil
    guard let loaded, prepare(track, loaded) else { return true }
    return resume(rate: rate)
  }

  func setRate(_ rate: Float) {
    playback?.rate = rate
    publish()
  }

  func tick() {
    guard isPlaying, let playback, playback.duration > 0 else { return }
    progress = playback.currentTime / playback.duration
  }

  func pause() {
    if advancing != nil { return stop() }
    guard isPlaying else { return }
    playback?.pause()
    isPlaying = false
    audio.endPlayback()
    publish()
  }

  public func stop() {
    let holdsAudio = isPlaying || advancing != nil
    advancing?.cancel()
    advancing = nil
    release()
    loadingId = nil
    roomId = nil
    if holdsAudio { audio.endPlayback() }
    nowPlaying?.clear()
  }

  public func leftRoom(_ roomId: String) {
    guard self.roomId == roomId, !isPlaying, advancing == nil else { return }
    stop()
  }

  private func release() {
    describing?.cancel()
    describing = nil
    playback?.stop()
    playback = nil
    file = nil
    track = nil
    shown = nil
    messageId = nil
    isPlaying = false
    progress = 0
    duration = 0
  }

  private func prepare(_ track: VoiceTrack, _ loaded: DownloadedMedia) -> Bool {
    guard let next = try? makePlayback(loaded.url) else { return false }
    self.track = track
    messageId = track.id
    file = loaded
    playback = next
    duration = next.duration
    next.onFinished = { [weak self] in self?.finished(track.id) }
    return true
  }

  private func holdAudio() -> Bool {
    audio.beginPlayback(preempted: { [weak self] in self?.pause() })
  }

  private func resume(rate: Float) -> Bool {
    guard canStart else { return false }
    guard holdAudio() else { return true }
    playback?.rate = rate
    guard playback?.play() == true else {
      audio.endPlayback()
      return false
    }
    isPlaying = true
    if let track, !track.isOwn { history.insert(track.id) }
    describe()
    return true
  }

  private func finished(_ id: String) {
    guard messageId == id, isPlaying else { return }
    guard let track, track.playsOn(), canStart, let next = following(track) else {
      return stop()
    }
    advance(to: next)
  }

  private func following(_ track: VoiceTrack) -> VoiceTrack? {
    track.next { history.contains($0) }
  }

  private func skip() {
    guard advancing == nil, canStart, let track, let next = following(track) else { return }
    guard isPlaying || holdAudio() else { return }
    advance(to: next)
  }

  private func advance(to next: VoiceTrack) {
    release()
    loadingId = next.id
    roomId = next.roomId
    let finishBackground = background?.begin("voice.next")
    advancing = Task {
      defer { finishBackground?() }
      let loaded = await next.load()
      guard !Task.isCancelled, loadingId == next.id else { return }
      guard let loaded, canStart, prepare(next, loaded) else { return stop() }
      loadingId = nil
      advancing = nil
      _ = resume(rate: PlaybackSpeedSetting.shared.speed.rawValue)
      guard isPlaying else { return stop() }
      announce(localized("Playing next voice message from \(next.senderName)"))
    }
  }

  private func describe() {
    guard let track else { return }
    describing?.cancel()
    shown = nil
    publish()
    describing = Task {
      guard await !hidesDetails(), !Task.isCancelled, self.track?.id == track.id else { return }
      shown = (track.senderName, track.roomName, nil)
      publish()
      let picture = await track.picture()
      guard !Task.isCancelled, self.track?.id == track.id, picture != nil else { return }
      shown?.picture = picture
      publish()
    }
  }

  private func publish() {
    guard let nowPlaying, let track, let playback else { return }
    let info = NowPlayingInfo(
      title: shown?.sender ?? localized("Voice message"), subtitle: shown?.room,
      picture: shown?.picture, duration: playback.duration, elapsed: playback.currentTime,
      rate: isPlaying ? playback.rate : 0, canSkip: following(track) != nil)
    nowPlaying.show(info) { [weak self] in self?.handle($0) }
  }

  private func handle(_ command: NowPlayingCommand) {
    switch command {
    case .play:
      guard !isPlaying, playback != nil else { return }
      _ = resume(rate: PlaybackSpeedSetting.shared.speed.rawValue)
    case .pause:
      pause()
    case .toggle:
      handle(isPlaying || advancing != nil ? .pause : .play)
    case .next:
      skip()
    case .seek(let time):
      guard let playback, playback.duration > 0 else { return }
      playback.currentTime = min(max(time, 0), playback.duration)
      progress = playback.currentTime / playback.duration
      publish()
    }
  }

  @objc nonisolated private func interrupted(_ notification: Notification) {
    let value = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
    guard value == AVAudioSession.InterruptionType.began.rawValue else { return }
    onMain { [weak self] in self?.pause() }
  }

  @objc nonisolated private func routeChanged(_ notification: Notification) {
    let value = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
    guard value == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
    onMain { [weak self] in self?.pause() }
  }

  nonisolated private func onMain(_ body: @escaping @MainActor @Sendable () -> Void) {
    if Thread.isMainThread {
      MainActor.assumeIsolated { body() }
    } else {
      Task { @MainActor in body() }
    }
  }
}
