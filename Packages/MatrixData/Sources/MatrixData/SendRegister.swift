import Foundation
import os

final class SendRegister: Sendable {
  private struct Block {
    var transactionId: String
    var recovers: Bool
  }

  private struct State {
    var count = 0
    var queued: [String: String] = [:]
    var blocked: [String: Block] = [:]
    var watchers: [UUID: AsyncStream<Int>.Continuation] = [:]

    var pending: Int { count + queued.values.count(where: { blocked[$0] == nil }) }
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

  func queue(_ transactionId: String, in roomId: String) {
    change { $0.queued[transactionId] = roomId }
  }

  func sent(_ transactionId: String, in roomId: String) {
    change {
      $0.queued[transactionId] = nil
      $0.blocked[roomId] = nil
    }
  }

  func cancelled(_ transactionId: String, in roomId: String) {
    change {
      $0.queued[transactionId] = nil
      if $0.blocked[roomId]?.transactionId == transactionId { $0.blocked[roomId] = nil }
    }
  }

  func replaced(_ transactionId: String, in roomId: String) {
    change {
      if $0.blocked[roomId]?.transactionId == transactionId { $0.blocked[roomId] = nil }
    }
  }

  func block(_ roomId: String, at transactionId: String, recovers: Bool) {
    change {
      if let block = $0.blocked[roomId], !block.recovers { return }
      $0.blocked[roomId] = Block(transactionId: transactionId, recovers: recovers)
    }
  }

  func unblock(_ roomId: String) {
    change { $0.blocked[roomId] = nil }
  }

  func unblockRecoverable() {
    change { $0.blocked = $0.blocked.filter { !$0.value.recovers } }
  }

  func forgetQueue() {
    change {
      $0.queued = [:]
      $0.blocked = [:]
    }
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
