import Domain
import Testing

@Suite struct DecryptRetryGateTests {
  @Test func aMissingKeyIsClaimedOnceUntilKeysArrive() {
    var gate = DecryptRetryGate()
    let first = gate.claim()
    let second = gate.claim()
    #expect(first)
    #expect(!second)
    gate.keysArrived()
    let afterKeys = gate.claim()
    let again = gate.claim()
    #expect(afterKeys)
    #expect(!again)
  }
}
