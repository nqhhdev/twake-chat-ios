import AVFoundation
import Domain
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct AudioSessionCoordinatorTests {
  @Test func playbackEndRestoresTheCategoryAndOptionsFromBeforePlay() {
    let session = FakeAudioSession(category: .ambient, options: .mixWithOthers)
    let audio = AudioSessionCoordinator(session: session)

    #expect(audio.beginPlayback {})
    #expect(session.category == .playback)
    #expect(session.categoryOptions.isEmpty)
    #expect(session.isActive)

    audio.endPlayback()
    #expect(session.category == .ambient)
    #expect(session.categoryOptions == .mixWithOthers)
    #expect(!session.isActive)
    #expect(session.deactivationOptions.contains(.notifyOthersOnDeactivation))
  }

  @Test func aSecondOwnerStopsTheFirstAndKeepsTheSnapshot() {
    let session = FakeAudioSession(category: .ambient)
    let audio = AudioSessionCoordinator(session: session)
    var stopped = 0

    #expect(
      audio.beginPlayback {
        stopped += 1
        audio.endPlayback()
      })
    #expect(audio.beginPlayback {})
    #expect(stopped == 1)
    #expect(session.category == .playback)
    audio.endPlayback()
    #expect(session.category == .ambient)
  }

  @Test(arguments: [true, false])
  func theCategoryStaysPlayAndRecordInACall(video: Bool) {
    let session = FakeAudioSession()
    let audio = AudioSessionCoordinator(session: session)
    audio.holdCall()
    audio.configureSystemCall(video: video)
    let changes = session.categoryChanges

    #expect(!audio.beginPlayback {})
    audio.endPlayback()

    #expect(session.category == .playAndRecord)
    #expect(session.mode == (video ? .videoChat : .voiceChat))
    #expect(session.categoryOptions.contains(.defaultToSpeaker) == video)
    #expect(session.categoryChanges == changes)
    #expect(session.activations.isEmpty)
  }

  @Test func aCallStopsPlaybackWithoutTouchingTheSessionAgain() {
    let session = FakeAudioSession(category: .ambient)
    let audio = AudioSessionCoordinator(session: session)
    var stopped = 0
    #expect(audio.beginPlayback { stopped += 1 })

    audio.configureSystemCall(video: true)
    audio.endPlayback()

    #expect(stopped == 1)
    #expect(session.category == .playAndRecord)
    #expect(session.activations == [true])
  }

  @Test func recordingIsRefusedInACall() {
    let session = FakeAudioSession()
    let audio = AudioSessionCoordinator(session: session)
    audio.holdCall()

    #expect(!audio.beginRecording {})
    #expect(session.categoryChanges == 0)
    #expect(session.activations.isEmpty)
  }

  @Test func recordingStopsPlaybackAndRefusesItWhileRunning() {
    let session = FakeAudioSession()
    let audio = AudioSessionCoordinator(session: session)
    var stopped = 0
    #expect(audio.beginPlayback { stopped += 1 })

    #expect(audio.beginRecording {})
    #expect(stopped == 1)
    #expect(!audio.beginPlayback {})
    #expect(session.category == .playAndRecord)

    audio.endRecording()
    #expect(!session.isActive)
  }

  @Test func theSessionIsReleasedOnlyWhenTheCallEndsOnBothSides() {
    let session = FakeAudioSession()
    let audio = AudioSessionCoordinator(session: session)
    audio.configureSystemCall(video: true)
    audio.holdCall()

    audio.releaseCall()
    #expect(session.activations.isEmpty)
    audio.releaseSystemCall()
    #expect(session.activations == [false])
    #expect(!audio.isInCall)
  }

  @Test func aVoiceRecordingIsRefusedBeforeAskingForTheMicrophone() async {
    let session = FakeAudioSession()
    let audio = AudioSessionCoordinator(session: session)
    audio.holdCall()
    let recorder = VoiceRecorder(requestPermission: {
      Issue.record("asked for the microphone during a call")
      return false
    })

    let started = await recorder.start(in: URL(filePath: "/dev/null"), audio: audio)

    #expect(!started)
    #expect(!recorder.isRecording)
    #expect(session.categoryChanges == 0)
  }
}
