import AVFoundation
import Domain
import Observation

@MainActor
protocol VoicePlayback: AnyObject {
  var currentTime: TimeInterval { get }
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

  var currentTime: TimeInterval { player.currentTime }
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

  @ObservationIgnored private var roomId: String?
  @ObservationIgnored private var playback: (any VoicePlayback)?
  @ObservationIgnored private var file: DownloadedMedia?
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

  func toggle(
    _ id: String, in room: String, rate: Float, load: @MainActor () async -> DownloadedMedia?
  ) async -> Bool {
    if messageId == id, playback != nil {
      if isPlaying {
        pause()
        return true
      }
      return resume(rate: rate)
    }
    guard loadingId != id else { return true }
    guard !audio.isInCall else { return false }
    stop()
    loadingId = id
    roomId = room
    let loaded = await load()
    guard loadingId == id else { return true }
    loadingId = nil
    guard let loaded, let next = try? makePlayback(loaded.url) else { return true }
    messageId = id
    file = loaded
    playback = next
    duration = next.duration
    next.onFinished = { [weak self] in self?.finished(id) }
    return resume(rate: rate)
  }

  func setRate(_ rate: Float) {
    playback?.rate = rate
  }

  func tick() {
    guard isPlaying, let playback, playback.duration > 0 else { return }
    progress = playback.currentTime / playback.duration
  }

  func pause() {
    guard isPlaying else { return }
    playback?.pause()
    isPlaying = false
    audio.endPlayback()
  }

  public func stop() {
    let wasPlaying = isPlaying
    playback?.stop()
    playback = nil
    file = nil
    messageId = nil
    loadingId = nil
    roomId = nil
    isPlaying = false
    progress = 0
    duration = 0
    if wasPlaying { audio.endPlayback() }
  }

  public func stop(roomId: String) {
    guard self.roomId == roomId else { return }
    stop()
  }

  private func resume(rate: Float) -> Bool {
    guard audio.beginPlayback(preempted: { [weak self] in self?.pause() }) else {
      return !audio.isInCall
    }
    playback?.rate = rate
    guard playback?.play() == true else {
      audio.endPlayback()
      return false
    }
    isPlaying = true
    return true
  }

  private func finished(_ id: String) {
    guard messageId == id, isPlaying else { return }
    isPlaying = false
    progress = 0
    audio.endPlayback()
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
