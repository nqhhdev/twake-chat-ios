import Foundation

@MainActor
protocol TypingClock: AnyObject {
  func armIdle(after duration: Duration, _ fire: @escaping @MainActor () -> Void)
  func disarm()
}

@MainActor
final class SleepTypingClock: TypingClock {
  private var task: Task<Void, Never>?

  func armIdle(after duration: Duration, _ fire: @escaping @MainActor () -> Void) {
    task?.cancel()
    task = Task { @MainActor in
      try? await Task.sleep(for: duration)
      guard !Task.isCancelled else { return }
      fire()
    }
  }

  func disarm() {
    task?.cancel()
    task = nil
  }
}

@MainActor
final class ManualTypingClock: TypingClock {
  private var fire: (@MainActor () -> Void)?

  func armIdle(after duration: Duration, _ fire: @escaping @MainActor () -> Void) {
    self.fire = fire
  }

  func disarm() { fire = nil }

  func advancePastIdle() {
    let fire = fire
    self.fire = nil
    fire?()
  }
}

/// Renews the room typing notice on each non-empty draft change and clears it when the draft is empty, the user
/// leaves, or the idle limit passes. One chain applies the notices, so an older "typing" cannot land after "stopped".
@MainActor
final class TypingNotices {
  static let idle = Duration.seconds(5)

  private let clock: any TypingClock
  private let send: @MainActor (Bool) async -> Void
  private var chain: Task<Void, Never>?
  private var announced = false
  private var generation = 0

  init(clock: any TypingClock, send: @escaping @MainActor (Bool) async -> Void) {
    self.clock = clock
    self.send = send
  }

  func draftChanged(to text: String) async {
    await enqueue { await self.apply(text) }
  }

  func stop() async {
    await enqueue { await self.becomeIdle() }
  }

  func settled() async {
    await chain?.value
  }

  private func enqueue(_ body: @escaping @MainActor () async -> Void) async {
    let previous = chain
    let task = Task { @MainActor in
      await previous?.value
      await body()
    }
    chain = task
    await task.value
  }

  private func apply(_ text: String) async {
    generation += 1
    let token = generation
    if text.isEmpty {
      await becomeIdle()
      return
    }
    await send(true)
    announced = true
    clock.armIdle(after: Self.idle) { [weak self] in
      guard let self else { return }
      let previous = self.chain
      let task = Task { @MainActor in
        await previous?.value
        guard token == self.generation, self.announced else { return }
        await self.becomeIdle()
      }
      self.chain = task
    }
  }

  private func becomeIdle() async {
    clock.disarm()
    generation += 1
    guard announced else { return }
    announced = false
    await send(false)
  }
}
