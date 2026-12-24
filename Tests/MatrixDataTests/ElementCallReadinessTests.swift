import Domain
import Foundation
import Testing

@testable import MatrixData

struct ElementCallReadinessTests {
  private final class SkippingClock: Clock, @unchecked Sendable {
    struct Instant: InstantProtocol {
      let offset: Duration
      func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
      func duration(to other: Instant) -> Duration { other.offset - offset }
      static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
    }

    private let lock = NSLock()
    private var current = Instant(offset: .zero)

    var now: Instant { lock.withLock { current } }
    var minimumResolution: Duration { .zero }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
      lock.withLock { current = max(current, deadline) }
    }
  }

  private actor Source {
    private var misses: Int

    init(misses: Int) { self.misses = misses }

    func next() -> Int? {
      guard misses > 0 else { return 1 }
      misses -= 1
      return nil
    }
  }

  @MainActor
  private final class Assertions: BackgroundAssertions {
    private(set) var begun: [String] = []
    private(set) var ended = 0

    func begin(_ name: String) -> @MainActor @Sendable () -> Void {
      begun.append(name)
      return { self.ended += 1 }
    }
  }

  @Test func theClientIsWaitedFor() async {
    let source = Source(misses: 2)
    let found = await SkippingClock().whenReady(within: .seconds(15)) {
      await source.next()
    }
    #expect(found == 1)
  }

  @Test func theWaitGivesUpWhenNoClientComesInTime() async {
    let clock = SkippingClock()
    let source = Source(misses: .max)
    let found = await clock.whenReady(within: .seconds(15), every: .seconds(1)) {
      await source.next()
    }
    #expect(found == nil)
    #expect(clock.now.offset == .seconds(15))
  }

  @Test func aDeclineHoldsABackgroundTaskWhileItWaitsAndAlwaysEndsIt() async {
    let clock = SkippingClock()
    let assertions = Assertions()
    let proxy = ElementCallProxy(
      clientProxy: { nil }, fallbackURL: nil, clientId: "test", background: assertions,
      clock: clock)
    await proxy.decline(roomId: "!a", notificationEventId: "$ring")
    #expect(await assertions.begun == ["Decline call"])
    #expect(await assertions.ended == 1)
    #expect(clock.now.offset == .seconds(15))
  }
}
