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
}
