import Foundation
import Testing

@testable import MatrixData

private actor Flight {
  private(set) var current = 0
  private(set) var started = 0
  private var held: [CheckedContinuation<Void, Never>] = []
  private var full: CheckedContinuation<Void, Never>?
  private var isReleased = false

  func enter() async {
    current += 1
    started += 1
    if current == ConcurrentRoomWork.limit {
      full?.resume()
      full = nil
    }
    if !isReleased { await withCheckedContinuation { held.append($0) } }
    current -= 1
  }

  func waitUntilFull() async {
    guard current < ConcurrentRoomWork.limit else { return }
    await withCheckedContinuation { full = $0 }
  }

  func release() {
    isReleased = true
    for continuation in held { continuation.resume() }
    held = []
  }
}

private final class Live: @unchecked Sendable {
  private let lock = NSLock()
  private var _count = 0
  private var _opened = 0

  var count: Int { lock.withLock { _count } }
  var opened: Int { lock.withLock { _opened } }

  func add(_ delta: Int) {
    lock.withLock {
      _count += delta
      if delta > 0 { _opened += delta }
    }
  }
}

private final class FakeTimeline: Sendable {
  private let live: Live

  init(_ live: Live) {
    self.live = live
    live.add(1)
  }

  deinit { live.add(-1) }
}

struct ActivityRoomWorkTests {
  private let ids = (0..<8).map(String.init)

  @Test func atMostFourRoomsAreInFlight() async {
    let flight = Flight()
    let task = Task {
      await ConcurrentRoomWork.collect(ids) { _ in
        await flight.enter()
        return 0
      }
    }
    await flight.waitUntilFull()
    for _ in 0..<32 { await Task.yield() }
    #expect(await flight.current == ConcurrentRoomWork.limit)

    await flight.release()

    #expect(await task.value.count == ids.count)
  }

  @Test func cancellingStartsNoMoreRooms() async {
    let flight = Flight()
    let task = Task {
      await ConcurrentRoomWork.collect(ids) { _ in
        await flight.enter()
        return 0
      }
    }
    await flight.waitUntilFull()
    task.cancel()
    await flight.release()
    _ = await task.value

    #expect(await flight.started == ConcurrentRoomWork.limit)
  }

  @Test func everyOpenedTimelineIsReleasedAlsoWhenItsReadFails() async {
    let live = Live()

    let found = await ActivityReactionsProxy.read(ids) { _ in
      .opened(FakeTimeline(live))
    } reactions: { roomId, _ in
      roomId == "0" ? nil : []
    }

    #expect(live.opened == ids.count)
    #expect(live.count == 0)
    #expect(found.keys.sorted() == Array(ids.dropFirst()))
  }

  @Test func aRoomNotJoinedIsEmptyAndAFailedOpenHasNoKey() async {
    let found = await ActivityReactionsProxy.read(["left", "broken"]) { roomId in
      roomId == "left"
        ? ActivityReactionsProxy.Opening<FakeTimeline>.notJoined : .failed
    } reactions: { _, _ in
      []
    }

    #expect(found == ["left": []])
  }
}
