import os

final class SendRegister: Sendable {
  private struct State {
    var count = 0
    var rooms: [String: Int] = [:]
    var voiceNotes: [String: Int] = [:]
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var active: Int { state.withLock { $0.count } }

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
    state.withLock {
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
}
