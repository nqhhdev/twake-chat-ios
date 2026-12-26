import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import Testing

@testable import TwakeChat

@MainActor
struct BackgroundSendTests {
  private actor SendingSync: SyncLifecycle {
    private(set) var calls: [String] = []
    private(set) var pending = 0
    private var watchers: [UUID: AsyncStream<Int>.Continuation] = [:]

    var watcherCount: Int { watchers.count }
    private var isPauseSlow = false
    private var pauseGate: CheckedContinuation<Void, Never>?

    var isPausing: Bool { pauseGate != nil }

    func slowThePause() { isPauseSlow = true }

    func finishThePause() {
      isPauseSlow = false
      pauseGate?.resume()
      pauseGate = nil
    }

    func pauseSync() async {
      calls.append("pause")
      if isPauseSlow { await withCheckedContinuation { pauseGate = $0 } }
    }
    func resumeSync() async { calls.append("resume") }
    func setSendQueueForeground(_ active: Bool) async {
      calls.append(active ? "foreground" : "background")
    }

    func pendingSendCounts() async -> AsyncStream<Int> {
      let id = UUID()
      let pipe = AsyncStream<Int>.makeStream(bufferingPolicy: .bufferingNewest(1))
      pipe.continuation.onTermination = { _ in Task { await self.remove(id) } }
      watchers[id] = pipe.continuation
      pipe.continuation.yield(pending)
      return pipe.stream
    }

    private func remove(_ id: UUID) { watchers[id] = nil }

    func send(_ count: Int) {
      pending = count
      for watcher in watchers.values { watcher.yield(count) }
    }
  }

  private final class FakeAssertions: BackgroundAssertions, @unchecked Sendable {
    @MainActor private(set) var began = 0
    @MainActor private(set) var ended = 0
    @MainActor private var expired: (@MainActor @Sendable () async -> Void)?
    @MainActor private var end: (@MainActor @Sendable () -> Void)?

    @MainActor func begin(_ name: String) -> @MainActor @Sendable () -> Void {
      began += 1
      var isEnded = false
      return { [self] in
        guard !isEnded else { return }
        isEnded = true
        ended += 1
      }
    }

    @MainActor func begin(
      _ name: String, expired: @escaping @MainActor @Sendable () async -> Void
    ) -> @MainActor @Sendable () -> Void {
      self.expired = expired
      let end = begin(name)
      self.end = end
      return end
    }

    @MainActor func expire() async {
      await expired?()
      end?()
    }
  }

  private let sync = SendingSync()
  private let clock = TestClock()
  private let assertions = FakeAssertions()
  private let tasks = FakeContinuedTasks()

  private func lifecycle() -> AppLifecycle {
    let lifecycle = AppLifecycle(
      sync: sync, push: PushCenter(repository: nil), clock: clock, assertions: assertions,
      continuedTasks: tasks)
    lifecycle.isInBackground = { false }
    return lifecycle
  }

  private func leave(_ lifecycle: AppLifecycle) {
    lifecycle.isInBackground = { true }
    lifecycle.phaseChanged(to: .background)
  }

  private func pauses() async -> Int {
    await sync.calls.filter { $0 == "pause" }.count
  }

  private func passTheGracePeriod() {
    clock.advance(by: AppLifecycle.gracePeriod)
  }

  private func passTime(until condition: () async -> Bool) async {
    await waitUntil {
      clock.advance(by: AppLifecycle.sendSettleDelay)
      return await condition()
    }
  }

  @Test func aContinuedSendKeepsTheQueueAfterTheBackgroundTimeUntilItEnds() async {
    let lifecycle = lifecycle()
    lifecycle.continuedSends.isActive = { true }
    await sync.send(1)
    _ = lifecycle.continuedSends.begin(bytes: ContinuedSendProgress.minimumBytes, roomId: "!r")
    let task = tasks.launch()
    leave(lifecycle)
    passTheGracePeriod()
    await waitUntil { await pauses() == 1 }
    await assertions.expire()
    #expect(await sync.calls == ["pause"])
    await sync.send(0)
    await passTime { await sync.calls.contains("background") }
    #expect(await sync.calls == ["pause", "background"])
    #expect(task.completions == [true])
  }

  @Test func nothingInFlightPausesAfterTheGracePeriod() async {
    let lifecycle = lifecycle()
    leave(lifecycle)
    #expect(await pauses() == 0)
    passTheGracePeriod()
    await waitUntil { assertions.ended == 1 }
    #expect(await sync.calls == ["pause", "background"])
  }

  @Test func aPendingSendKeepsTheQueueAndTheTaskButNotSync() async {
    let lifecycle = lifecycle()
    await sync.send(1)
    leave(lifecycle)
    passTheGracePeriod()
    await waitUntil { await sync.watcherCount == 1 }
    #expect(await sync.calls == ["pause"])
    #expect(assertions.ended == 0)
    await sync.send(0)
    await passTime { assertions.ended == 1 }
    #expect(await sync.calls == ["pause", "background"])
  }

  @Test func oneOfTwoSendsEndingDoesNotEndTheWait() async {
    let lifecycle = lifecycle()
    await sync.send(2)
    leave(lifecycle)
    passTheGracePeriod()
    await waitUntil { await sync.watcherCount == 1 }
    await sync.send(1)
    for _ in 0..<50 { await Task.yield() }
    #expect(assertions.ended == 0)
    await sync.send(0)
    await passTime { assertions.ended == 1 }
  }

  @Test func theEndOfTheSystemTimePausesAndEndsTheTask() async {
    let lifecycle = lifecycle()
    await sync.send(1)
    leave(lifecycle)
    await assertions.expire()
    #expect(await sync.calls == ["pause", "background"])
    #expect(assertions.ended == 1)
  }

  @Test func aPreparationThatEndsAfterTheSystemTimeChangesNothing() async {
    let lifecycle = lifecycle()
    await sync.send(1)
    leave(lifecycle)
    passTheGracePeriod()
    await waitUntil { await sync.watcherCount == 1 }
    await assertions.expire()
    await sync.send(0)
    for _ in 0..<50 { await Task.yield() }
    #expect(await sync.calls == ["pause", "background"])
    #expect(assertions.ended == 1)
  }

  @Test func comingBackBeforeTheEndEndsTheTaskWithoutAPause() async {
    let lifecycle = lifecycle()
    await sync.send(1)
    leave(lifecycle)
    lifecycle.isInBackground = { false }
    lifecycle.phaseChanged(to: .active)
    #expect(assertions.ended == assertions.began)
    passTheGracePeriod()
    await sync.send(0)
    for _ in 0..<50 { await Task.yield() }
    #expect(await pauses() == 0)
  }

  @Test func leavingAgainDuringASlowPauseKeepsTheNewTask() async {
    let lifecycle = lifecycle()
    await sync.send(1)
    await sync.slowThePause()
    leave(lifecycle)
    passTheGracePeriod()
    await waitUntil { await sync.isPausing }
    lifecycle.isInBackground = { false }
    lifecycle.phaseChanged(to: .active)
    leave(lifecycle)
    await sync.finishThePause()
    await waitUntil { await sync.calls.contains("foreground") }
    #expect(await sync.calls == ["pause", "resume", "foreground"])
    #expect(assertions.began == 2)
    #expect(assertions.ended == 1)
    passTheGracePeriod()
    await sync.send(0)
    await passTime { assertions.ended == 2 }
    #expect(await sync.calls == ["pause", "resume", "foreground", "pause", "background"])
  }

  @Test func aCallKeepsSyncAndStillEndsTheTask() async {
    let lifecycle = lifecycle()
    lifecycle.isSyncNeeded = { true }
    await sync.send(1)
    leave(lifecycle)
    await assertions.expire()
    #expect(await sync.calls.isEmpty)
    #expect(assertions.ended == 1)
  }

  @Test func aSendThatStartsAgainWhileSettlingIsWaitedFor() async {
    let lifecycle = lifecycle()
    await sync.send(1)
    leave(lifecycle)
    passTheGracePeriod()
    await waitUntil { await sync.watcherCount == 1 }
    await sync.send(0)
    await waitUntil { await sync.watcherCount == 0 }
    await sync.send(1)
    for _ in 0..<50 { await Task.yield() }
    clock.advance(by: AppLifecycle.sendSettleDelay)
    for _ in 0..<50 { await Task.yield() }
    #expect(assertions.ended == 0)
    await sync.send(0)
    await passTime { assertions.ended == 1 }
  }

  @Test func stoppingEndsTheTaskWithASendInFlight() async {
    let lifecycle = lifecycle()
    await sync.send(1)
    leave(lifecycle)
    await lifecycle.stop()
    #expect(assertions.ended == assertions.began)
    #expect(await pauses() == 1)
  }
}
