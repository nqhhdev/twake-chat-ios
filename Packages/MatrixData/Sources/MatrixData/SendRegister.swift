import os

final class SendRegister: Sendable {
  private let count = OSAllocatedUnfairLock(initialState: 0)

  var active: Int { count.withLock { $0 } }

  func hold() -> @Sendable () -> Void {
    count.withLock { $0 += 1 }
    let isHeld = OSAllocatedUnfairLock(initialState: true)
    return { [count] in
      let release = isHeld.withLock { held in
        defer { held = false }
        return held
      }
      if release { count.withLock { $0 -= 1 } }
    }
  }
}
