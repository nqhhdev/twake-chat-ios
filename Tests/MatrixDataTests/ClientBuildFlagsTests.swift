import Testing

@testable import MatrixData

struct ClientBuildFlagsTests {
  @Test func restoreNeverDiscoversSlidingSync() {
    let native = ClientBuildFlagsFactory.flags(
      mode: .restore(memoryConstrained: false), storedIsNative: true)
    #expect(native.slidingSync == .native)
    #expect(!native.memoryConstrained)
    let none = ClientBuildFlagsFactory.flags(
      mode: .restore(memoryConstrained: true), storedIsNative: false)
    #expect(none.slidingSync == .none)
    #expect(none.memoryConstrained)
  }

  @Test func signInDiscoversSlidingSync() {
    let flags = ClientBuildFlagsFactory.flags(mode: .signIn)
    #expect(flags.slidingSync == .discoverNative)
    #expect(!flags.memoryConstrained)
  }
}
