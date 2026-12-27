import Testing

@testable import Room

struct MissedScrollTests {
  @Test func aJumpThatArrivesWhileTheReaderDragsIsNotScrolledToAgain() {
    #expect(MissedScroll.arming(rowId: "a", anchorY: 0.5, isDragging: true) == nil)
    #expect(MissedScroll.arming(rowId: "a", anchorY: 0.5, isDragging: false)?.rowId == "a")
  }

  @Test func theSecondScrollFiresOnlyWhenTheRowIsNotOnScreen() {
    let missed = MissedScroll(rowId: "a", anchorY: 0.5)

    #expect(missed.fires(shown: ["b"]))
    #expect(missed.fires(shown: []))
    #expect(!missed.fires(shown: ["a", "b"]))
  }
}
