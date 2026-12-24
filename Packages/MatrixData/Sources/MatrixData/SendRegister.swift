import Foundation
import os

final class SendRegister: Sendable {
  private struct State {
    var count = 0
    var queued: Set<String> = []
    var watchers: [UUID: AsyncStream<Int>.Continuation] = [:]

    var pending: Int { count + queued.count }
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var active: Int { state.withLock { $0.count } }

  var pending: Int { state.withLock { $0.pending } }

  func hold() -> @Sendable () -> Void {
    change { $0.count += 1 }
    let isHeld = OSAllocatedUnfairLock(initialState: true)
    return { [self] in
      let release = isHeld.withLock { held in
        defer { held = false }
        return held
      }
      if release { change { $0.count -= 1 } }
    }
  }

  func queue(_ transactionId: String) {
    change { $0.queued.insert(transactionId) }
  }

  func dequeue(_ transactionId: String) {
    change { $0.queued.remove(transactionId) }
  }

  func forgetQueue() {
    change { $0.queued = [] }
  }

  func changes() -> AsyncStream<Int> {
    let id = UUID()
    let pipe = AsyncStream<Int>.makeStream(bufferingPolicy: .bufferingNewest(1))
    pipe.continuation.onTermination = { [weak self] _ in
      self?.state.withLock { $0.watchers[id] = nil }
    }
    state.withLock {
      $0.watchers[id] = pipe.continuation
      pipe.continuation.yield($0.pending)
    }
    return pipe.stream
  }

  private func change(_ body: @Sendable (inout State) -> Void) {
    state.withLock {
      body(&$0)
      let pending = $0.pending
      for watcher in $0.watchers.values { watcher.yield(pending) }
    }
  }
}
