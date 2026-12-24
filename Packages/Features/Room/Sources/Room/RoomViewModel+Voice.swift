import Domain
import Foundation

extension RoomViewModel {
  var isComposerReplaced: Bool {
    !canSendMessages || successorRoomId != nil || blockedUserId != nil
  }

  func composerWentAway(_ recorder: VoiceRecorder) {
    guard let recording = recorder.stop(keep: isComposerReplaced) else { return }
    discardUnsentVoice()
    unsentVoice = recording
  }

  func send(voice recording: VoiceRecorder.Recording) async {
    await send(
      attachment: .voice(duration: recording.duration, waveform: recording.waveform),
      fileURL: recording.url, mimeType: "audio/mp4", size: nil)
    remove(recording)
  }

  func sendUnsentVoice() async {
    guard !isComposerReplaced, let recording = unsentVoice else { return }
    unsentVoice = nil
    await send(voice: recording)
  }

  func discardUnsentVoice() {
    guard let recording = unsentVoice else { return }
    unsentVoice = nil
    remove(recording)
  }

  private func remove(_ recording: VoiceRecorder.Recording) {
    try? FileManager.default.removeItem(at: recording.url.deletingLastPathComponent())
  }
}
