import AVFoundation
import Testing

@testable import Room

@MainActor
struct VoicePlaybackAudioSessionTests {
  private final class FakeAudioSession: AudioSessionConfiguring {
    var category: AVAudioSession.Category
    var categoryOptions: AVAudioSession.CategoryOptions
    private(set) var active = false
    private(set) var deactivationOptions: AVAudioSession.SetActiveOptions = []

    init(category: AVAudioSession.Category, options: AVAudioSession.CategoryOptions) {
      self.category = category
      self.categoryOptions = options
    }

    func setCategory(_ category: AVAudioSession.Category, options: AVAudioSession.CategoryOptions)
      throws
    {
      self.category = category
      self.categoryOptions = options
    }

    func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions) throws {
      self.active = active
      if !active { deactivationOptions = options }
    }
  }

  @Test func playbackEndRestoresTheCategoryAndOptionsFromBeforePlay() {
    let session = FakeAudioSession(category: .ambient, options: .mixWithOthers)
    let playback = VoicePlaybackAudioSession(session: session)

    playback.begin()
    #expect(session.category == .playback)
    #expect(session.categoryOptions.isEmpty)
    #expect(session.active)

    playback.end()
    #expect(session.category == .ambient)
    #expect(session.categoryOptions == .mixWithOthers)
    #expect(!session.active)
    #expect(session.deactivationOptions.contains(.notifyOthersOnDeactivation))
  }

  @Test func anInterruptionRestoresTheCategoryAndOptionsFromBeforePlay() {
    let session = FakeAudioSession(category: .soloAmbient, options: [])
    let playback = VoicePlaybackAudioSession(session: session)

    playback.begin()
    playback.interrupted()

    #expect(session.category == .soloAmbient)
    #expect(session.categoryOptions.isEmpty)
    #expect(!session.active)
    #expect(session.deactivationOptions.contains(.notifyOthersOnDeactivation))
  }

  @Test func theSecondPlaybackKeepsTheSnapshotUntilEveryPlaybackEnds() {
    let session = FakeAudioSession(category: .ambient, options: .mixWithOthers)
    let playback = VoicePlaybackAudioSession(session: session)

    playback.begin()
    playback.begin()
    playback.end()
    #expect(session.category == .playback)

    playback.end()
    #expect(session.category == .ambient)
    #expect(session.categoryOptions == .mixWithOthers)
  }
}
