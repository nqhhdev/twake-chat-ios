import Foundation
import Testing

@testable import Domain

private final class ManualClock: Clock, @unchecked Sendable {
  struct Instant: InstantProtocol {
    var offset: Duration
    func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
    func duration(to other: Instant) -> Duration { other.offset - offset }
    static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
  }

  private let fired: AsyncStream<Void>
  private let fire: AsyncStream<Void>.Continuation

  init() { (fired, fire) = AsyncStream<Void>.makeStream() }

  var now: Instant { Instant(offset: .zero) }
  var minimumResolution: Duration { .zero }

  func timeOut() { fire.yield() }

  func sleep(until deadline: Instant, tolerance: Duration?) async throws {
    for await _ in fired { return }
    throw CancellationError()
  }
}

private final class StuckOperation: Sendable {
  private let started = AsyncStream<Void>.makeStream()
  private let ended = AsyncStream<Void>.makeStream()

  func run() async {
    started.continuation.yield()
    let ended = ended.stream
    await Task.detached { for await _ in ended { return } }.value
  }

  func begun() async {
    for await _ in started.stream { return }
  }

  func finish() { ended.continuation.yield() }

  func finishingWhenCancelled(_ test: () async -> Void) async {
    await withTaskCancellationHandler {
      await test()
    } onCancel: {
      finish()
    }
  }
}

struct TimeoutTests {
  @Test func theWorkWinsWhenItFinishesFirst() async throws {
    let value = try await withTimeout(.seconds(1), clock: ManualClock()) { 7 }
    #expect(value == 7)
  }

  @Test func aSignalThatNeverComesTimesOut() async {
    let clock = ManualClock()
    let (never, _) = AsyncStream<Void>.makeStream()
    clock.timeOut()
    await #expect(throws: WaitTimeout.self) {
      try await withTimeout(.seconds(1), clock: clock) {
        for await _ in never { return }
      }
    }
  }

  @Test(.timeLimit(.minutes(1))) func anOperationThatIgnoresCancellationIsLeftBehind() async {
    let clock = ManualClock()
    let stuck = StuckOperation()
    clock.timeOut()
    await stuck.finishingWhenCancelled {
      await #expect(throws: WaitTimeout.self) {
        try await withTimeout(.seconds(1), clock: clock) { await stuck.run() }
      }
    }
    stuck.finish()
  }

  @Test(.timeLimit(.minutes(1))) func aCancelledCallerDoesNotWaitForSuchAnOperation() async {
    let stuck = StuckOperation()
    let caller = Task {
      try await withTimeout(.seconds(1), clock: ManualClock()) { await stuck.run() }
    }
    await stuck.finishingWhenCancelled {
      await stuck.begun()
      caller.cancel()
      await #expect(throws: CancellationError.self) { try await caller.value }
    }
    stuck.finish()
  }

  @Test func theErrorOfTheWorkComesThrough() async {
    await #expect(throws: URLError.self) {
      try await withTimeout(.seconds(1), clock: ManualClock()) { throw URLError(.badURL) }
    }
  }
}
