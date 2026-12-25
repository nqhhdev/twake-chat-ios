import Testing

@testable import AppShared

struct ConcurrentMapTests {
  @Test(.timeLimit(.minutes(1)))
  func atMostTheLimitRunsAtOnceAndTheOrderIsKept() async {
    let gate = Gate()
    let mapping = Task {
      await Array(0..<20).concurrentMap(atMost: 8) { value in
        await gate.pass()
        return value * 10
      }
    }

    for released in 0..<20 {
      while await gate.waiting < min(8, 20 - released) { await Task.yield() }
      await gate.releaseNewest()
    }

    #expect(await mapping.value == (0..<20).map { $0 * 10 })
    #expect(await gate.peak == 8)
  }

  @Test func anEmptyArrayMapsToNothing() async {
    #expect(await [Int]().concurrentMap(atMost: 8) { $0 } == [])
  }
}

private actor Gate {
  private var held: [CheckedContinuation<Void, Never>] = []
  private(set) var peak = 0

  var waiting: Int { held.count }

  func pass() async {
    await withCheckedContinuation { continuation in
      held.append(continuation)
      peak = max(peak, held.count)
    }
  }

  func releaseNewest() {
    held.removeLast().resume()
  }
}
