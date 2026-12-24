import AVFoundation
import Domain
import Foundation
import Room

@MainActor
final class SilentAudioSession: AudioSessionDevice {
  let category = AVAudioSession.Category.soloAmbient
  let mode = AVAudioSession.Mode.default
  let categoryOptions: AVAudioSession.CategoryOptions = []
  let outputRoute = CallOutputRoute.speaker

  func setCategory(
    _ category: AVAudioSession.Category, mode: AVAudioSession.Mode,
    options: AVAudioSession.CategoryOptions
  ) throws {}
  func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions) throws {}
  func useRoute(_ route: CallOutputRoute) {}
}

extension CallCenter {
  convenience init(history: (any CallHistoryStoring)? = nil) {
    self.init(audio: AudioSessionCoordinator(session: SilentAudioSession()), history: history)
  }

  convenience init(
    system: any CallSystemReporting, history: (any CallHistoryStoring)? = nil
  ) {
    self.init(
      audio: AudioSessionCoordinator(session: SilentAudioSession()), system: system,
      history: history)
  }
}

extension CallKitReporter {
  convenience init(provider: any CallProviding, clock: any Clock<Duration> = ContinuousClock()) {
    self.init(
      provider: provider, audio: AudioSessionCoordinator(session: SilentAudioSession()),
      clock: clock)
  }
}
