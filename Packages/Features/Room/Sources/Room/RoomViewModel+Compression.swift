import Domain
import Foundation

extension RoomViewModel {
  public func cancelCompression() {
    guard let shownCompression else { return }
    preparations[shownCompression]?.cancel()
  }

  func continuedSend(of item: AttachmentLoader.Loaded) -> (any ContinuedSend)? {
    switch item.kind {
    case .image, .video, .file: continuedSends?.begin(bytes: item.size, roomId: roomId)
    case .audio, .voice: nil
    }
  }

  func cancellablePreparation(
    of item: AttachmentLoader.Loaded, quality: MediaQuality, continued: (any ContinuedSend)?
  ) async throws -> MediaPreparer.Prepared {
    let id = UUID()
    let directory = outgoingDirectory
    let report: @Sendable (Double) -> Void = { [weak self] fraction in
      Task { @MainActor in self?.compression(id, didReach: fraction, to: continued) }
    }
    let task = Task {
      try await MediaPreparer.prepare(
        item.fileURL, kind: item.kind, mimeType: item.mimeType, size: item.size,
        quality: quality, in: directory, progress: report)
    }
    preparations[id] = task
    defer {
      preparations[id] = nil
      compressions[id] = nil
      showCompression()
    }
    let ready = try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
    if task.isCancelled {
      if ready.isCopy {
        try? FileManager.default.removeItem(at: ready.fileURL.deletingLastPathComponent())
      }
      throw CancellationError()
    }
    return ready
  }

  private func compression(
    _ id: UUID, didReach fraction: Double, to continued: (any ContinuedSend)?
  ) {
    continued?.compressed(fraction)
    guard preparations[id] != nil else { return }
    compressions[id] = fraction
    showCompression()
  }

  private func showCompression() {
    if shownCompression.flatMap({ compressions[$0] }) == nil {
      shownCompression = compressions.keys.first
    }
    compressionProgress = shownCompression.flatMap { compressions[$0] }
  }

  func beginSend() {
    sendsInFlight += 1
    sendHolds.append(repository.holdSend())
  }

  func endSend() {
    sendHolds.popLast()?()
    sendsInFlight -= 1
    guard sendsInFlight == 0 else { return }
    let waiting = sendWaiters
    sendWaiters = []
    for waiter in waiting { waiter.resume() }
  }

  func sendsToFinish() async {
    while sendsInFlight > 0 {
      await withCheckedContinuation { sendWaiters.append($0) }
    }
  }

  func timelineOpened() {
    isOpeningTimeline = false
    let waiting = openWaiters
    openWaiters = []
    for waiter in waiting { waiter.resume() }
  }

  func timelineToOpen() async {
    while isOpeningTimeline {
      await withCheckedContinuation { openWaiters.append($0) }
    }
  }

  func takeReply() -> ComposerMode? {
    guard case .reply = composerMode else { return nil }
    let taken = composerMode
    composerMode = .new
    return taken
  }

  func giveBack(_ reply: ComposerMode?, caption: String) {
    guard draft.isEmpty, composerMode == .new else { return }
    draft = caption
    if let reply { composerMode = reply }
  }

  static func eventId(of reply: ComposerMode?) -> String? {
    if case .reply(let eventId, _) = reply { eventId } else { nil }
  }
}
