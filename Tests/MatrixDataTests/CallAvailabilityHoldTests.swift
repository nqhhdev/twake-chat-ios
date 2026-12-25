import Domain
import Testing

@testable import MatrixData

struct CallAvailabilityHoldTests {
  private let start = ContinuousClock.now

  @Test(arguments: [CallAvailability.unknown, .unavailable])
  func aNegativeAnswerIsNotAskedAgainForAMinute(answer: CallAvailability) {
    var hold = CallAvailabilityHold()
    hold.keep(answer, for: "@a:x", at: start)

    #expect(hold.answer(for: "@a:x", at: start + .seconds(59)) == answer)
    #expect(hold.answer(for: "@a:x", at: start + .seconds(60)) == nil)
    #expect(hold.answer(for: "@b:x", at: start) == nil)
  }

  @Test func anAvailableAnswerClearsTheHold() {
    var hold = CallAvailabilityHold()
    hold.keep(.unknown, for: "@a:x", at: start)
    hold.keep(.available, for: "@a:x", at: start)

    #expect(hold.answer(for: "@a:x", at: start) == nil)
  }
}
