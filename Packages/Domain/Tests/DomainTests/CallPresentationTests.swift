import Domain
import Testing

struct CallPresentationTests {
  @Test func theDefaultTextSizeKeepsElementCallsOwnScale() {
    #expect(CallTextSize.large.fontScale == 1)
  }

  @Test(
    arguments: zip(
      CallTextSize.allCases,
      [0.85, 0.9, 0.95, 1, 1.1, 1.2, 1.35, 1.5, 1.5, 1.5, 1.5, 1.5]))
  func eachTextSizeHasItsScale(size: CallTextSize, scale: Double) {
    #expect(size.fontScale == scale)
  }

  @Test func aCallAsksForTheLobbyUnlessToldOtherwise() {
    #expect(!CallPresentation().skipLobby)
    #expect(!CallPresentation().isVoice)
  }
}
