import Foundation
import Testing

@testable import AppShared

struct MemoryWarningsTests {
  private final class Count: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = 0

    var value: Int { lock.withLock { stored } }
    func add() { lock.withLock { stored += 1 } }
  }

  @Test func eachWarningReachesTheCacheUntilItIsGone() {
    let center = NotificationCenter()
    let count = Count()
    var warnings: MemoryWarnings? = MemoryWarnings(center)
    warnings?.follow { count.add() }

    center.post(name: MemoryWarnings.name, object: nil)
    center.post(name: MemoryWarnings.name, object: nil)
    #expect(count.value == 2)

    warnings = nil
    center.post(name: MemoryWarnings.name, object: nil)
    #expect(count.value == 2)
  }
}
