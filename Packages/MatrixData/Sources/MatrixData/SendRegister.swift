import Foundation
import os

final class SendRegister: Sendable {
  private struct Block {
    var transactionId: String
    var recovers: Bool
  }

  private struct State {
    var count = 0
    var rooms: [String: Int] = [:]
    var voiceNotes: [String: Int] = [:]
    var queued: [String: String] = [:]
    var blocked: [String: Block] = [:]
    var watchers: [UUID: AsyncStream<Int>.Continuation] = [:]

    var pending: Int { count + queued.values.count(where: { blocked[$0] == nil }) }
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var active: Int { state.withLock { $0.count } }

  var pending: Int { state.withLock { $0.pending } }

  func hasBlockedSend(in roomIds: Set<String>) -> Bool {
    state.withLock { state in
      state.queued.values.contains { roomIds.contains($0) && state.blocked[$0] != nil }
    }
  }

  func active(in roomId: String) -> Int { state.withLock { $0.rooms[roomId] ?? 0 } }

  func hasVoiceNote(in roomId: String) -> Bool {
    state.withLock { ($0.voiceNotes[roomId] ?? 0) > 0 }
  }

  func hold(in roomId: String? = nil) -> @Sendable () -> Void {
    add(1, in: roomId)
    return once { [self] in add(-1, in: roomId) }
  }

  func holdVoiceNote(in roomId: String) -> @Sendable () -> Void {
    state.withLock { $0.voiceNotes[roomId, default: 0] += 1 }
    return once { [state] in state.withLock { $0.voiceNotes[roomId, default: 0] -= 1 } }
  }

  private func add(_ delta: Int, in roomId: String?) {
    change {
      $0.count += delta
      if let roomId { $0.rooms[roomId, default: 0] += delta }
    }
  }

  private func once(_ release: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
    let isHeld = OSAllocatedUnfairLock(initialState: true)
    return {
      let first = isHeld.withLock { held in
        defer { held = false }
        return held
      }
      if first { release() }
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
