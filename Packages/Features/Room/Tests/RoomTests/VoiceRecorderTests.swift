import DomainTestSupport
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct VoiceRecorderTests {
  private final class Capture: VoiceCapture {
    let url: URL
    let currentTime: TimeInterval = 5
    init(url: URL) { self.url = url }
    func record() -> Bool { true }
    func stop() {}
    func updateMeters() {}
    func averagePower(forChannel channelNumber: Int) -> Float { 0 }
  }

  @MainActor private final class Permission {
    private(set) var isAsked = false
    var answer: Bool?

    func ask() async -> Bool {
      isAsked = true
      await waitUntil(ignoringCancellation: true) { answer != nil }
      return answer ?? false
    }
  }

  private let audio = AudioSessionCoordinator(session: FakeAudioSession(category: .ambient))
  private let account = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

  @Test func aCancelledHoldStopsTheRecordingAndAllowsPlaybackAgain() async {
    let recorder = VoiceRecorder(requestPermission: { true }, makeCapture: Capture.init)
    recorder.holdChanged(true)
    _ = await recorder.start(in: account, audio: audio)
    #expect(recorder.isRecording)

    recorder.holdChanged(false)

    #expect(!recorder.isRecording)
    #expect(audio.beginPlayback {})
  }

  @Test func aHoldCancelledWhileAskingForTheMicrophoneRecordsNothing() async {
    let permission = Permission()
    let recorder = VoiceRecorder(
      requestPermission: {
        await permission.ask()
      }, makeCapture: Capture.init)
    recorder.holdChanged(true)
    let starting = Task { await recorder.start(in: account, audio: audio) }
    await waitUntil { permission.isAsked }

    recorder.holdChanged(false)
    permission.answer = true
    _ = await starting.value

    #expect(!recorder.isRecording)
    #expect(audio.beginPlayback {})
  }
}
