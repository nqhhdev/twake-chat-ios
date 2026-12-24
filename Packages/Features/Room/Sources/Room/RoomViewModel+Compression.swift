import Foundation

extension RoomViewModel {
  public func cancelCompression() {
    for preparation in preparations.values { preparation.cancel() }
  }

  func cancellablePreparation(
    of item: AttachmentLoader.Loaded, quality: MediaQuality
  ) async throws -> MediaPreparer.Prepared {
    let id = UUID()
    let directory = outgoingDirectory
    let report: @Sendable (Double) -> Void = { [weak self] fraction in
      Task { @MainActor in self?.compression(id, didReach: fraction) }
    }
    let task = Task {
      try await MediaPreparer.prepare(
        item.fileURL, kind: item.kind, mimeType: item.mimeType, size: item.size,
        quality: quality, in: directory, progress: report)
    }
    preparations[id] = task
    defer {
      preparations[id] = nil
      if preparations.isEmpty { compressionProgress = nil }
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

  private func compression(_ id: UUID, didReach fraction: Double) {
    guard preparations[id] != nil else { return }
    compressionProgress = fraction
  }
}
