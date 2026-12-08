import AVFoundation

protocol AudioSessionConfiguring: AnyObject {
  var category: AVAudioSession.Category { get }
  var categoryOptions: AVAudioSession.CategoryOptions { get }
  func setCategory(_ category: AVAudioSession.Category, options: AVAudioSession.CategoryOptions)
    throws
  func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions) throws
}

private struct AudioSessionSnapshot: Equatable {
  var category: AVAudioSession.Category
  var options: AVAudioSession.CategoryOptions
}

private final class LiveAudioSession: AudioSessionConfiguring {
  private let session = AVAudioSession.sharedInstance()

  var category: AVAudioSession.Category { session.category }
  var categoryOptions: AVAudioSession.CategoryOptions { session.categoryOptions }

  func setCategory(_ category: AVAudioSession.Category, options: AVAudioSession.CategoryOptions)
    throws
  {
    try session.setCategory(category, options: options)
  }

  func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions) throws {
    try session.setActive(active, options: options)
  }
}

@MainActor
final class VoicePlaybackAudioSession {
  static let shared = VoicePlaybackAudioSession(session: LiveAudioSession())

  private let session: any AudioSessionConfiguring
  private var snapshot: AudioSessionSnapshot?
  private var holders = 0

  init(session: any AudioSessionConfiguring) {
    self.session = session
  }

  func begin() {
    if holders == 0 {
      snapshot = AudioSessionSnapshot(category: session.category, options: session.categoryOptions)
      try? session.setCategory(.playback, options: [])
      try? session.setActive(true, options: [])
    }
    holders += 1
  }

  func end(restore: Bool = true) {
    guard holders > 0 else { return }
    holders -= 1
    guard holders == 0 else { return }
    if restore {
      applySnapshot()
    } else {
      snapshot = nil
    }
  }

  func interrupted() {
    holders = 0
    applySnapshot()
  }

  private func applySnapshot() {
    guard let snapshot else { return }
    try? session.setCategory(snapshot.category, options: snapshot.options)
    try? session.setActive(false, options: [.notifyOthersOnDeactivation])
    self.snapshot = nil
  }
}
