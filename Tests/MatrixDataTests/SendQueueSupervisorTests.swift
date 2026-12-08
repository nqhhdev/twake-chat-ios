import Foundation
import Testing

@testable import MatrixData

struct SendQueueSupervisorTests {
  private struct ImmediateClock: Clock {
    struct Instant: InstantProtocol {
      var offset: Duration

      static func < (lhs: Self, rhs: Self) -> Bool { lhs.offset < rhs.offset }

      func advanced(by duration: Duration) -> Self {
        Self(offset: offset + duration)
      }

      func duration(to other: Self) -> Duration { other.offset - offset }
    }

    var now: Instant { Instant(offset: .zero) }
    var minimumResolution: Duration { .zero }

    func sleep(until deadline: Instant, tolerance: Instant.Duration?) async throws {}
  }

  private actor Enables {
    private(set) var count = 0
    func mark() { count += 1 }
  }

  private func until(_ condition: () async -> Bool) async {
    for _ in 0..<10_000 {
      if await condition() { return }
      await Task.yield()
    }
  }

  private func supervisor(_ enables: Enables) -> (
    SendQueueSupervisor,
    AsyncStream<SendQueueFailure>.Continuation,
    AsyncStream<Bool>.Continuation,
    AsyncStream<Bool>.Continuation,
    Task<Void, Never>
  ) {
    let failures = AsyncStream<SendQueueFailure>.makeStream()
    let network = AsyncStream<Bool>.makeStream()
    let foreground = AsyncStream<Bool>.makeStream()
    let supervisor = SendQueueSupervisor(
      enableAll: { await enables.mark() }, clock: ImmediateClock())
    let task = Task {
      await supervisor.run(
        failures: failures.stream, network: network.stream, foreground: foreground.stream)
    }
    return (supervisor, failures.continuation, network.continuation, foreground.continuation, task)
  }

  @Test func recoverableErrorThenNetworkEnablesOnce() async {
    let enables = Enables()
    let (supervisor, failures, network, foreground, task) = supervisor(enables)
    foreground.yield(true)
    await until { await supervisor.handled >= 1 }
    network.yield(false)
    await until { await supervisor.handled >= 2 }
    failures.yield(SendQueueFailure(isRecoverable: true))
    await until { await supervisor.handled >= 3 }
    #expect(await enables.count == 0)
    network.yield(true)
    await until { await enables.count == 1 }
    network.yield(true)
    await until { await supervisor.handled >= 5 }
    for _ in 0..<30 { await Task.yield() }
    #expect(await enables.count == 1)
    task.cancel()
  }

  @Test func unrecoverableErrorDoesNotEnable() async {
    let enables = Enables()
    let (supervisor, failures, network, foreground, task) = supervisor(enables)
    foreground.yield(true)
    await until { await supervisor.handled >= 1 }
    network.yield(false)
    await until { await supervisor.handled >= 2 }
    failures.yield(SendQueueFailure(isRecoverable: false))
    await until { await supervisor.handled >= 3 }
    network.yield(true)
    await until { await supervisor.handled >= 4 }
    foreground.yield(false)
    await until { await supervisor.handled >= 5 }
    foreground.yield(true)
    await until { await supervisor.handled >= 6 }
    for _ in 0..<30 { await Task.yield() }
    #expect(await enables.count == 0)
    task.cancel()
  }

  @Test func foregroundWithQueuesOffEnablesOnce() async {
    let enables = Enables()
    let (supervisor, failures, network, foreground, task) = supervisor(enables)
    network.yield(true)
    await until { await supervisor.handled >= 1 }
    foreground.yield(false)
    await until { await supervisor.handled >= 2 }
    failures.yield(SendQueueFailure(isRecoverable: true))
    await until { await supervisor.handled >= 3 }
    #expect(await enables.count == 0)
    foreground.yield(true)
    await until { await enables.count == 1 }
    for _ in 0..<30 { await Task.yield() }
    #expect(await enables.count == 1)
    task.cancel()
  }

  @Test func repeatedRecoverableErrorsStopAtTheCapUntilTheNetworkChanges() async {
    let enables = Enables()
    let (supervisor, failures, network, foreground, task) = supervisor(enables)
    foreground.yield(true)
    await until { await supervisor.handled >= 1 }
    network.yield(true)
    await until { await supervisor.handled >= 2 }
    for attempt in 1...SendQueueBackoff.maxAttempts {
      failures.yield(SendQueueFailure(isRecoverable: true))
      await until {
        let count = await enables.count
        let idle = await supervisor.isIdle
        return count == attempt && idle
      }
    }
    failures.yield(SendQueueFailure(isRecoverable: true))
    await until { await supervisor.handled >= 2 + SendQueueBackoff.maxAttempts + 1 }
    for _ in 0..<30 { await Task.yield() }
    #expect(await enables.count == SendQueueBackoff.maxAttempts)
    network.yield(false)
    await until { await supervisor.handled >= 2 + SendQueueBackoff.maxAttempts + 2 }
    network.yield(true)
    await until { await enables.count == SendQueueBackoff.maxAttempts + 1 }
    task.cancel()
  }
}
