import Domain
import Foundation
import MatrixRustSDK
import os

final class QueuedUploadWatch: SendQueueListener {
  private struct State {
    var isLive = false
    var isStopped = false
    var queued: Set<String> = []
    var media: String?
    var handle: TaskHandle?
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let report: UploadProgress

  init(report: @escaping UploadProgress) {
    self.report = report
  }

  var isStopped: Bool { state.withLock { $0.isStopped } }

  func replayEnded(holding handle: TaskHandle?) {
    let late = state.withLock { state in
      state.isLive = true
      if !state.isStopped { state.handle = handle }
      return state.isStopped
    }
    if late { handle?.cancel() }
  }

  func stop() {
    let handle = state.withLock { state in
      defer { state.handle = nil }
      state.isStopped = true
      return state.handle
    }
    handle?.cancel()
  }

  func onUpdate(update: RoomSendQueueUpdate) {
    switch update {
    case .newLocalEvent(let transactionId):
      state.withLock { if $0.isLive { $0.queued.insert(transactionId) } }
    case .mediaUpload(let transactionId, _, _, let progress):
      let isOurs = state.withLock { state in
        guard !state.isStopped, state.queued.contains(transactionId),
          state.media == nil || state.media == transactionId
        else { return false }
        state.media = transactionId
        return true
      }
      if isOurs, progress.total > 0 {
        report(min(1, Double(progress.current) / Double(progress.total)))
      }
    case .sentEvent(let transactionId, _), .cancelledLocalEvent(let transactionId):
      if state.withLock({ $0.media == transactionId }) { stop() }
    case .sendError, .retryEvent, .replacedLocalEvent:
      break
    }
  }
}

extension TimelineProxy {
  func queuedUploadWatch(reporting report: UploadProgress?) async -> QueuedUploadWatch? {
    guard let report, let room = try? openedState().room else { return nil }
    let watch = QueuedUploadWatch(report: report)
    do {
      let handle = try await room.subscribeToSendQueueUpdates(listener: watch)
      watch.replayEnded(holding: handle)
      return watch
    } catch {
      DebugLog.failure("watchUpload", error)
      return nil
    }
  }
}
