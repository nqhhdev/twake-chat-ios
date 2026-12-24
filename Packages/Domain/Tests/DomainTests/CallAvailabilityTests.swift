import Domain
import Testing

struct CallAvailabilityTests {
  @Test func onlyAKnownAnswerOverwritesWhatWasStored() {
    #expect(CallAvailability.available.knownAvailable == true)
    #expect(CallAvailability.unavailable.knownAvailable == false)
    #expect(CallAvailability.unknown.knownAvailable == nil)
  }
}
