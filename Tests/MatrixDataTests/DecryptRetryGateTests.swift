import Domain
import Testing

struct DecryptRetryGateTests {
  @Test func aMissingKeyIsClaimedOnceUntilKeysArrive() {
    var gate = DecryptRetryGate()
    let first = gate.claim()
    let second = gate.claim()
    #expect(first)
    #expect(!second)
    #expect(gate.settled)
    gate.keysArrived()
    #expect(!gate.settled)
    let afterKeys = gate.claim()
    let again = gate.claim()
    #expect(afterKeys)
    #expect(!again)
  }
}
