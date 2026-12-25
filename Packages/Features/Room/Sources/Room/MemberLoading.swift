struct LoadOrder {
  private var started = 0
  private var applied = 0

  mutating func start() -> Int {
    started += 1
    return started
  }

  mutating func accepts(_ load: Int) -> Bool {
    guard load > applied else { return false }
    applied = load
    return true
  }
}

@MainActor
final class Debounce {
  private let settle: Duration
  private let clock: any Clock<Duration>
  private var waiting: Task<Void, Never>?
  private var cap: Task<Void, Never>?
  private var running: Task<Void, Never>?

  init(settle: Duration, clock: any Clock<Duration>) {
    self.settle = settle
    self.clock = clock
  }

  func callAsFunction(_ action: @escaping @MainActor () async -> Void) {
    waiting?.cancel()
    waiting = fire(after: settle, action)
    if cap == nil { cap = fire(after: settle * 10, action) }
  }

  private func fire(
    after delay: Duration, _ action: @escaping @MainActor () async -> Void
  ) -> Task<Void, Never> {
    Task { [clock] in
      do { try await clock.sleep(for: delay) } catch { return }
      guard !Task.isCancelled else { return }
      cancel()
      running = Task { await action() }
    }
  }

  private func cancel() {
    waiting?.cancel()
    cap?.cancel()
    waiting = nil
    cap = nil
  }

  func finish() async {
    if Task.isCancelled { cancel() }
    await waiting?.value
    await running?.value
  }
}
