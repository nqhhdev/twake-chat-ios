import Domain
import Foundation
import Testing

@testable import MatrixData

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

private final class SteppingClock: Clock, @unchecked Sendable {
  struct Instant: InstantProtocol {
    var offset: Duration
    func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
    func duration(to other: Instant) -> Duration { other.offset - offset }
    static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
  }

  private let lock = NSLock()
  private var current = Instant(offset: .zero)

  var now: Instant { lock.withLock { current } }
  var minimumResolution: Duration { .zero }

  func sleep(until deadline: Instant, tolerance: Duration?) async throws {
    lock.withLock { current = deadline }
  }
}

struct SignalWaitTests {
  @Test func aWaiterGetsTheValuePublishedLater() async {
    var waiters = ValueWaiters<String>()
    let values = waiters.values(current: nil)
    waiters.publish("client")
    let found = await ValueWaiters<String>.first(
      of: values, within: .seconds(15), clock: ManualClock())
    #expect(found == "client")
  }

  @Test func aWaiterGivesUpWhenTheTimeIsUp() async {
    var waiters = ValueWaiters<String>()
    let clock = ManualClock()
    let values = waiters.values(current: nil)
    clock.timeOut()
    let found = await ValueWaiters<String>.first(of: values, within: .seconds(15), clock: clock)
    #expect(found == nil)
  }

  @Test func theRoomListWaitEndsWhenTheListLoads() async {
    let waiter = RoomListLoadingWaiter()
    waiter.onUpdate(state: .loaded(maximumNumberOfRooms: 1))
    await waiter.wait(for: .seconds(10), clock: ManualClock())
  }

  @Test func theRoomListWaitIsBoundedWhenTheListNeverLoads() async {
    let waiter = RoomListLoadingWaiter()
    let clock = ManualClock()
    clock.timeOut()
    await waiter.wait(for: .seconds(10), clock: clock)
  }

  @Test func cancellingWaitsForATaskThatNeverEndsOnlyUpToTheLimit() async {
    let clock = SteppingClock()
    await SyncBoundObjects.waitUntilFinished(clock: clock) { false }
    #expect(clock.now.offset >= .seconds(1))
    #expect(clock.now.offset < .seconds(2))
  }

  @Test func theNameFilterKeepsLeftRoomsOut() {
    guard case .all(let filters) = RoomListProxy.nameFilter("harbour"), filters.count == 2,
      case .nonLeft = filters[0], case .normalizedMatchRoomName(let pattern) = filters[1]
    else {
      Issue.record("unexpected filter")
      return
    }
    #expect(pattern == "harbour")
  }
}
