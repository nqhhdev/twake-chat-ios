import XCTest

final class RestorePlaceFlowTests: XCTestCase {
  override func setUp() { continueAfterFailure = false }

  @MainActor func testAKilledAppComesBackToTheSameChatAndMessage() {
    let app = E2EApp.launch()
    signIn(app)
    openRoom(app, named: "E2E History")
    XCTAssertTrue(message(app, containing: "History 300").waitForExistence(timeout: Self.timeout))

    for _ in 0..<2 {
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
        forDuration: 0.05,
        thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)),
        withVelocity: .slow, thenHoldForDuration: 0.2)
    }
    guard let anchor = visibleMessage(app, prefix: "History ") else {
      return XCTFail("A history message after scrolling")
    }
    let label = anchor.label

    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: Self.timeout))
    app.terminate()
    app.launchEnvironment["E2E_RESET_SESSION"] = nil
    app.launch()

    let restored = app.staticTexts[label].firstMatch
    XCTAssertTrue(restored.waitForExistence(timeout: Self.timeout), "Same chat, \(label)")
    XCTAssertTrue(restored.isHittable, "\(label) is on screen")
    XCTAssertFalse(app.staticTexts["History 300"].isHittable, "Not back at the bottom")
  }
}
