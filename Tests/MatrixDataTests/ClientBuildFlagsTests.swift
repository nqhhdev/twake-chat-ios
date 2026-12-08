import Testing

@testable import MatrixData

struct ClientBuildFlagsTests {
  @Test(arguments: [ClientRestoreKind.app, .notificationExtension])
  func restoreNeverSetsDiscoverNative(kind: ClientRestoreKind) {
    for storedIsNative in [true, false] {
      let flags = ClientBuildFlagsFactory.flags(
        mode: .restore(kind), storedIsNative: storedIsNative)
      #expect(!Self.discovers(flags.slidingSync))
    }
  }

  @Test func signInDiscoversSlidingSync() {
    let flags = ClientBuildFlagsFactory.flags(mode: .signIn)
    #expect(flags.slidingSync == .discoverNative)
    #expect(ClientBuildFlagsFactory.versionBuilder(flags.slidingSync) == .discover)
    #expect(!flags.memoryConstrained)
    #expect(flags.request == nil)
  }

  @Test func aStoredNativeSessionRestoresNative() {
    let flags = ClientBuildFlagsFactory.flags(mode: .restore(.app), storedIsNative: true)
    #expect(flags.slidingSync == .native)
    #expect(ClientBuildFlagsFactory.versionBuilder(flags.slidingSync) == .stable)
  }

  @Test func appRestoreDoesNotConstrainTheClient() {
    let flags = ClientBuildFlagsFactory.flags(mode: .restore(.app), storedIsNative: true)
    #expect(!flags.memoryConstrained)
    #expect(flags.request == nil)
  }

  @Test func notificationExtensionRestoreBoundsRequests() {
    let flags = ClientBuildFlagsFactory.flags(
      mode: .restore(.notificationExtension), storedIsNative: true)
    let request = ClientBuildFlagsFactory.notificationRequest
    #expect(flags.memoryConstrained)
    #expect(flags.request == request)
    #expect(request.timeout <= 30_000)
    #expect(request.maxRetryTime <= 30_000)
    #expect(request.readTimeout <= 30_000)
  }

  private static func discovers(_ choice: SlidingSyncBuildChoice) -> Bool {
    switch ClientBuildFlagsFactory.versionBuilder(choice) {
    case .discover, .discoverStable, .discoverUnstable: true
    case .none, .stable, .unstable: false
    }
  }
}
