import Foundation
import Testing

@testable import Domain

private final class ScriptedClock: Clock, @unchecked Sendable {
  struct Instant: InstantProtocol {
    var offset: Duration
    func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
    func duration(to other: Instant) -> Duration { other.offset - offset }
    static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
  }

  private let lock = NSLock()
  private var current = Instant(offset: .zero)
  private let tick: @Sendable (_ second: Int) async -> Void

  init(_ tick: @escaping @Sendable (_ second: Int) async -> Void = { _ in }) { self.tick = tick }

  var now: Instant { lock.withLock { current } }
  var minimumResolution: Duration { .zero }
  var seconds: Int { Int(now.offset.components.seconds) }

  func sleep(until deadline: Instant, tolerance: Duration?) async throws {
    try Task.checkCancellation()
    lock.withLock { current = deadline }
    await tick(seconds)
    try Task.checkCancellation()
  }
}

private final class Upload: Sendable {
  private let reporters = AsyncStream<@Sendable (Int) -> Void>.makeStream()
  private let ended = AsyncStream<Void>.makeStream()

  func run(_ report: @escaping @Sendable (Int) -> Void) async {
    reporters.continuation.yield(report)
    for await _ in ended.stream { return }
  }

  func reporter() async -> (@Sendable (Int) -> Void)? {
    for await report in reporters.stream { return report }
    return nil
  }

  func finish() { ended.continuation.yield() }
}

private func untilCancelled() async {
  let (never, keep) = AsyncStream<Void>.makeStream()
  for await _ in never {}
  keep.finish()
}

struct StallTimeoutTests {
  private func wait(
    on clock: ScriptedClock, total: Duration = .seconds(300),
    isOffline: @escaping @Sendable () async -> Bool = { false },
    _ work: @escaping @Sendable (@escaping @Sendable (Int) -> Void) async throws -> Void
  ) async throws {
    try await withStallTimeout(
      stall: .seconds(30), offline: .seconds(10), total: total, clock: clock, isOffline: isOffline,
      work)
  }

  @Test(.timeLimit(.minutes(1))) func progressEveryFiveSecondsIsWaitedFor() async throws {
    let upload = Upload()
    let reporter = Task { await upload.reporter() }
    let clock = ScriptedClock { second in
      if second % 5 == 0 { await reporter.value?(second) }
      if second == 60 {
        upload.finish()
        await untilCancelled()
      }
    }

    try await wait(on: clock) { await upload.run($0) }

    #expect(clock.seconds == 60)
  }

  @Test(.timeLimit(.minutes(1))) func noProgressEndsAtTheStallLimit() async {
    let clock = ScriptedClock()

    await #expect(throws: WaitTimeout.self) {
      try await wait(on: clock) { _ in await untilCancelled() }
    }

    #expect(clock.seconds == 30)
  }

  @Test(.timeLimit(.minutes(1)))
  func aFirstProgressAfterTwentyFiveSecondsIsWaitedFor() async throws {
    let upload = Upload()
    let reporter = Task { await upload.reporter() }
    let clock = ScriptedClock { second in
      if second == 25 { await reporter.value?(1) }
      if second == 50 {
        upload.finish()
        await untilCancelled()
      }
    }

    try await wait(on: clock) { await upload.run($0) }

    #expect(clock.seconds == 50)
  }

  @Test(.timeLimit(.minutes(1))) func anErrorEndsTheWaitAtOnce() async {
    let clock = ScriptedClock { _ in await untilCancelled() }

    await #expect(throws: URLError.self) {
      try await wait(on: clock) { _ in throw URLError(.badServerResponse) }
    }
  }

  @Test(.timeLimit(.minutes(1))) func aShortOfflineReportIsWaitedThrough() async throws {
    let upload = Upload()
    let clock = ScriptedClock { second in
      if second == 20 {
        upload.finish()
        await untilCancelled()
      }
    }
    let isOffline: @Sendable () async -> Bool = {
      (1...3).contains(clock.seconds) || (5...13).contains(clock.seconds)
    }

    try await wait(on: clock, isOffline: isOffline) { await upload.run($0) }

    #expect(clock.seconds == 20)
  }

  @Test(.timeLimit(.minutes(1))) func tenSecondsOfflineEndTheWait() async {
    let clock = ScriptedClock()
    let isOffline: @Sendable () async -> Bool = { clock.seconds >= 3 }

    await #expect(throws: WentOffline.self) {
      try await wait(on: clock, isOffline: isOffline) { _ in await untilCancelled() }
    }

    #expect(clock.seconds == 12)
  }

  @Test(.timeLimit(.minutes(1))) func endlessProgressStopsAtTheTotalLimit() async {
    let upload = Upload()
    let reporter = Task { await upload.reporter() }
    let clock = ScriptedClock { second in await reporter.value?(second) }

    await #expect(throws: WaitTimeout.self) {
      try await wait(on: clock, total: .seconds(30)) { await upload.run($0) }
    }

    #expect(clock.seconds == 30)
    upload.finish()
  }
}
