import Domain
import Foundation
import MatrixRustSDK

enum SyncBackoff {
  static let steps: [Duration] = [.seconds(1), .seconds(2), .seconds(5), .seconds(30)]

  static func delay(for attempt: Int) -> Duration {
    let index = min(max(attempt, 1), steps.count) - 1
    return steps[index]
  }
}

enum SyncStateMapping {
  static func domain(_ state: SyncServiceState) -> SyncState {
    switch state {
    case .idle: .idle
    case .running: .running
    case .terminated: .terminated
    case .error: .error
    case .offline: .offline
    }
  }
}

actor SyncRecovery {
  private let start: @Sendable () async -> Void
  private let sleep: @Sendable (Duration) async -> Void
  private var attempt = 0
  private var pending: Task<Void, Never>?

  init(
    start: @escaping @Sendable () async -> Void,
    sleep: @escaping @Sendable (Duration) async -> Void = { duration in
      try? await Task.sleep(for: duration)
    }
  ) {
    self.start = start
    self.sleep = sleep
  }

  func receive(_ state: SyncState) {
    switch state {
    case .error:
      guard pending == nil else { return }
      attempt += 1
      let delay = SyncBackoff.delay(for: attempt)
      pending = Task {
        await sleep(delay)
        guard !Task.isCancelled else { return }
        pending = nil
        await start()
      }
    case .terminated, .offline:
      cancelPending()
    case .running:
      cancelPending()
      attempt = 0
    case .idle:
      break
    }
  }

  func cancelPending() {
    pending?.cancel()
    pending = nil
  }
}
