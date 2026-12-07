import Testing

@testable import MatrixData

private actor FlightCounter {
  private(set) var current = 0
  private var waiters: [CheckedContinuation<Void, Never>] = []
  private var gate: CheckedContinuation<Void, Never>?

  func enter() async {
    current += 1
    if current >= ConcurrentRoomWork.limit, let gate {
      self.gate = nil
      gate.resume()
    }
    await withCheckedContinuation { waiters.append($0) }
    current -= 1
  }

  func waitUntilFull() async {
    if current >= ConcurrentRoomWork.limit { return }
    await withCheckedContinuation { gate = $0 }
  }

  func release() {
    let pending = waiters
    waiters = []
    for waiter in pending { waiter.resume() }
  }
}

/// The mute rule of a thread matches the one the web client writes (`MatrixAccountPrefs.saveThreadPref`), so the server
/// and every client stay silent for it (ADR 0023).
struct ThreadPrefsProxyTests {
  @Test func theMuteRuleMatchesTheRoomAThreadRelationAndItsRoot() {
    #expect(
      ThreadPrefsProxy.muteConditions(roomId: "!room:x", threadId: "$root:x") == [
        .eventMatch(key: "room_id", pattern: "!room:x"),
        .eventPropertyIs(key: "content.m\\.relates_to.rel_type", value: .string(value: "m.thread")),
        .eventPropertyIs(key: "content.m\\.relates_to.event_id", value: .string(value: "$root:x")),
      ])
  }

  @Test func atMostFourThreadPaginationsAreInFlight() async {
    let flight = FlightCounter()
    let ids = (0..<8).map(String.init)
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
    let values = await task.value
    #expect(values.count == ids.count)
  }
}
