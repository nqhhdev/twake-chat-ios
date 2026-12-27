import Testing

@testable import MatrixData

struct NamelessRoomRuleTests {
  private func accepts(
    wasStored: Bool = true, startFailed: Bool = false, isSyncDown: Bool = false,
    waited: Duration = .zero
  ) -> Bool {
    ClientProxy.acceptsNamelessRoom(
      wasStored: wasStored, startFailed: startFailed, isSyncDown: isSyncDown, waited: waited,
      timeout: .seconds(10))
  }

  @Test
  func aStoredRoomWaitsAboutTwoSecondsWhileSyncRuns() {
    #expect(!accepts())
    #expect(!accepts(waited: .milliseconds(1_900)))
    #expect(accepts(waited: .seconds(2)))
  }

  @Test
  func aStoredRoomIsReturnedAtOnceWhenSyncIsDown() {
    #expect(accepts(isSyncDown: true))
  }

  @Test
  func aRoomThatSyncBringsStillNeedsItsName() {
    #expect(!accepts(wasStored: false, waited: .seconds(5)))
    #expect(!accepts(wasStored: false, isSyncDown: true))
  }

  @Test
  func aRoomInTheStoreIsReturnedWhenSyncCannotStart() {
    #expect(accepts(startFailed: true))
    #expect(accepts(wasStored: false, startFailed: true))
  }

  @Test
  func theDeadlineReturnsWhateverTheStoreHolds() {
    #expect(accepts(wasStored: false, waited: .seconds(10)))
  }
}
