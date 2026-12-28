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
    guard let label = middleMessage(app) else {
      return XCTFail("A history message after scrolling")
    }

    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: Self.timeout), "In the background")
    app.activate()
    let answers = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "isHittable == true"), object: composer(app))
    XCTAssertEqual(XCTWaiter().wait(for: [answers], timeout: Self.timeout), .completed, "Back")
    app.terminate()
    app.launchEnvironment["E2E_RESET_SESSION"] = nil
    app.launch()
    XCTAssertTrue(
      app.buttons["E2E History, 2 members"].waitForExistence(timeout: Self.timeout), "Same chat")
    XCTAssertTrue(composer(app).waitForExistence(timeout: Self.timeout), "Composer")

    let restored = app.staticTexts[label].firstMatch
    XCTAssertTrue(restored.waitForExistence(timeout: Self.timeout), "\(label) is loaded")
    XCTAssertTrue(restored.isHittable, "\(label) is on screen")
    XCTAssertFalse(app.staticTexts["History 300"].isHittable, "Not back at the bottom")
    XCTAssertEqual(app.state, .runningForeground, "Still running")
  }

  @MainActor private func middleMessage(_ app: XCUIApplication) -> String? {
    guard visibleMessage(app, prefix: "History ") != nil else { return nil }
    let query = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "History "))
    return (0..<query.count).map { query.element(boundBy: $0) }
      .filter(\.isHittable)
      .min { abs($0.frame.midY - app.frame.midY) < abs($1.frame.midY - app.frame.midY) }?.label
  }
}
