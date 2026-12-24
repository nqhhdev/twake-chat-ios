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
    let (answers, answer) = AsyncStream.makeStream(of: Bool.self)
    let (questions, asked) = AsyncStream.makeStream(of: Void.self)
    let recorder = VoiceRecorder(
      requestPermission: {
        asked.yield()
        for await granted in answers { return granted }
        return false
      }, makeCapture: Capture.init)
    recorder.holdChanged(true)
    let starting = Task { await recorder.start(in: account, audio: audio) }
    for await _ in questions { break }

    recorder.holdChanged(false)
    answer.yield(true)
    _ = await starting.value

    #expect(!recorder.isRecording)
    #expect(audio.beginPlayback {})
  }
}
