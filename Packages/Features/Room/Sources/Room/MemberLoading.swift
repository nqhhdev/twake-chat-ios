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
  private let longest: Duration
  private var deadline: ContinuousClock.Instant?
  private var waiting: Task<Void, Never>?
  private var running: Task<Void, Never>?

  init(settle: Duration) {
    self.settle = settle
    longest = settle * 10
  }

  func callAsFunction(_ action: @escaping @MainActor () async -> Void) {
    let now = ContinuousClock.now
    let latest = deadline ?? now.advanced(by: longest)
    deadline = latest
    let due = min(now.advanced(by: settle), latest)
    waiting?.cancel()
    waiting = Task {
      do { try await Task.sleep(until: due, clock: .continuous) } catch { return }
      deadline = nil
      running = Task { await action() }
    }
  }

  func finish() async {
    if Task.isCancelled { waiting?.cancel() }
    await waiting?.value
    await running?.value
  }
}
