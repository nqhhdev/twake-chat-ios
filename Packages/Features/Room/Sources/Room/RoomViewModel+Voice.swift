import Domain
import Foundation

extension RoomViewModel {
  var isComposerReplaced: Bool {
    !canSendMessages || successorRoomId != nil || blockedUserId != nil
  }

  func stopRecording(_ recorder: VoiceRecorder) {
    guard let recording = recorder.stop(keep: isComposerReplaced) else { return }
    keep(recording)
  }

  func releaseRecording(_ recorder: VoiceRecorder, cancelled: Bool) -> VoiceRecorder.Recording? {
    guard let recording = recorder.stop(keep: !cancelled) else { return nil }
    guard isComposerReplaced else { return recording }
    keep(recording)
    return nil
  }

  public func leaveChat() {
    capturesReadPosition = true
    isLeft = true
    unreadVisit += 1
    dropFocus()
    pendingEventId = nil
    mediaGate.hideRevealed()
    discardUnsentVoice()
    openedThread?.discardUnsentVoice()
    forgetPlaceOfLeftList()
    closeTimeline()
    openedThread?.closeTimeline()
  }

  func closeThread() {
    isClosedThread = true
    discardUnsentVoice()
    closeTimeline()
  }

  func send(voice recording: VoiceRecorder.Recording) async {
    await send(
      attachment: .voice(duration: recording.duration, waveform: recording.waveform),
      fileURL: recording.url, mimeType: "audio/mp4", size: nil)
    remove(recording)
  }

  func sendUnsentVoice() async {
    guard !isComposerReplaced, let recording = unsentVoice else { return }
    releaseVoice()
    await send(voice: recording)
  }

  func discardUnsentVoice() {
    guard let recording = unsentVoice else { return }
    releaseVoice()
    remove(recording)
  }

  private func keep(_ recording: VoiceRecorder.Recording) {
    guard !isClosedThread else { return remove(recording) }
    discardUnsentVoice()
    unsentVoice = recording
    releaseVoiceNote = repository.holdVoiceNote()
  }

  private func releaseVoice() {
    unsentVoice = nil
    releaseVoiceNote?()
    releaseVoiceNote = nil
  }

  private func remove(_ recording: VoiceRecorder.Recording) {
    try? FileManager.default.removeItem(at: recording.url.deletingLastPathComponent())
  }
}
