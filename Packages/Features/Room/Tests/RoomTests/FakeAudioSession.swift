import AVFoundation
import Domain

@testable import Room

@MainActor
final class FakeAudioSession: AudioSessionDevice {
  private(set) var category: AVAudioSession.Category
  private(set) var mode = AVAudioSession.Mode.default
  private(set) var categoryOptions: AVAudioSession.CategoryOptions
  private(set) var activations: [Bool] = []
  private(set) var deactivationOptions: AVAudioSession.SetActiveOptions = []
  private(set) var categoryChanges = 0
  private(set) var outputRoute = CallOutputRoute.speaker
  private(set) var usedRoutes: [CallOutputRoute] = []

  init(
    category: AVAudioSession.Category = .soloAmbient, options: AVAudioSession.CategoryOptions = []
  ) {
    self.category = category
    categoryOptions = options
  }

  var isActive: Bool { activations.last == true }

  func setCategory(
    _ category: AVAudioSession.Category, mode: AVAudioSession.Mode,
    options: AVAudioSession.CategoryOptions
  ) throws {
    self.category = category
    self.mode = mode
    categoryOptions = options
    categoryChanges += 1
  }

  func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions) throws {
    activations.append(active)
    if !active { deactivationOptions = options }
  }

  func useRoute(_ route: CallOutputRoute) {
    usedRoutes.append(route)
    outputRoute = route
  }
}

extension AudioSessionCoordinator {
  static func fake() -> AudioSessionCoordinator {
    AudioSessionCoordinator(session: FakeAudioSession())
  }
}

extension CallCenter {
  convenience init(
    system: (any CallSystemReporting)? = nil, history: (any CallHistoryStoring)? = nil,
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.init(audio: .fake(), system: system, history: history, now: now)
  }
}

extension CallKitReporter {
  convenience init(
    provider: any CallProviding, clock: any Clock<Duration> = ContinuousClock()
  ) {
    self.init(provider: provider, audio: .fake(), clock: clock)
  }
}
