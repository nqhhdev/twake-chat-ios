import Foundation
import Testing

@testable import AppShared

struct MemoryPressureTests {
  @Test func criticalWinsOverAWarning() {
    #expect(MemoryPressure.level(of: .warning) == .warning)
    #expect(MemoryPressure.level(of: .critical) == .critical)
    #expect(MemoryPressure.level(of: [.warning, .critical]) == .critical)
  }
}
