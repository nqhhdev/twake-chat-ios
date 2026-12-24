import DomainTestSupport
import Testing
import os

struct WaitUntilTests {
  private final class JumpingClock: Sendable {
    private let time = OSAllocatedUnfairLock(initialState: ContinuousClock.now)

    @Sendable func now() -> ContinuousClock.Instant { time.withLock { $0 } }

    func jump(by duration: Duration) {
      time.withLock { $0 = $0.advanced(by: duration) }
    }
  }

  @Test func aStallOfThreeMinutesAtTheWrongMomentDoesNotEndTheWait() async {
    let clock = JumpingClock()
    var checks = 0
    await waitUntil(within: .seconds(10), now: clock.now) {
      checks += 1
      if checks == 1 { clock.jump(by: .seconds(180)) }
      return checks == 5
    }
    #expect(checks == 5)
  }

  @Test func aConditionThatStaysFalseStillEndsTheWait() async {
    let clock = JumpingClock()
    var checks = 0
    await withKnownIssue {
      await waitUntil(within: .seconds(10), now: clock.now) {
        checks += 1
        clock.jump(by: .seconds(180))
        return false
      }
    }
    #expect(checks == 11)
  }

  @Test func onlyTimeInWhichTheProcessRanIsCounted() {
    let start = ContinuousClock.now
    var waited = RunningTime(from: start)
    waited.advance(to: start.advanced(by: .milliseconds(10)))
    waited.advance(to: start.advanced(by: .seconds(180)))
    #expect(waited.elapsed == .milliseconds(10) + RunningTime.longestStep)
  }
}
