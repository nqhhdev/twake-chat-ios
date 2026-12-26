import XCTest

final class DragOnMessageFlowTests: XCTestCase {
  override func setUp() { continueAfterFailure = false }

  @MainActor func testAFastDragThatStartsOnAMessageScrollsTheTimeline() {
    let app = E2EApp.launch()
    signIn(app)
    openRoom(app, named: "E2E History")
    XCTAssertTrue(message(app, containing: "History 300").waitForExistence(timeout: Self.timeout))
    let newest = message(app, containing: "History 297")
    XCTAssertTrue(newest.waitForExistence(timeout: Self.timeout))
    let before = newest.frame.minY

    let start = newest.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    start.press(
      forDuration: 0, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 250)),
      withVelocity: .fast, thenHoldForDuration: 0)

    let scrolled = expectation(
      for: NSPredicate { _, _ in !newest.exists || newest.frame.minY > before + 100 },
      evaluatedWith: nil)
    XCTAssertEqual(
      XCTWaiter.wait(for: [scrolled], timeout: 5), .completed, "The timeline followed the drag")
  }
}
