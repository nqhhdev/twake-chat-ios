import DesignSystem
import XCTest

final class ChatPreviewFlowTests: XCTestCase {
  override func setUp() { continueAfterFailure = false }

  @MainActor func testATapOnThePreviewOpensTheChat() {
    let app = E2EApp.launch()
    signIn(app)
    let row = chatRow(app, named: "E2E Chat")

    row.swipeLeft()
    XCTAssertTrue(app.buttons["Leave"].waitForExistence(timeout: Self.timeout), "Swipe actions")
    XCTAssertTrue(app.buttons["Favourite"].exists || app.buttons["Unfavourite"].exists)
    keep(app, "swipe")
    row.swipeRight()
    waitUntilGone(app.buttons["Leave"], "The swipe actions close")

    row.press(forDuration: 1)
    tapWhenReady(app.buttons["Leave"], "Leave in the menu")
    XCTAssertTrue(
      message(app, containing: "You will no longer receive its messages.").waitForExistence(
        timeout: Self.timeout), "Leaving asks first")
    keep(app, "leave")
    app.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: 8, dy: app.frame.midY))
      .tap()

    row.press(forDuration: 1)
    let open = app.buttons["Open"]
    XCTAssertTrue(open.waitForExistence(timeout: Self.timeout), "The menu")
    keep(app, "menu")
    app.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: 8, dy: app.frame.midY))
      .tap()
    waitUntilGone(open, "A tap outside closes the menu")
    XCTAssertTrue(row.isHittable, "The list is back")

    row.press(forDuration: 1)
    XCTAssertTrue(open.waitForExistence(timeout: Self.timeout), "The menu again")
    tapWhenReady(app.otherElements["Preview"].firstMatch, "The preview")

    XCTAssertTrue(composer(app).waitForExistence(timeout: Self.timeout), "The chat opens")
  }

  @MainActor private func keep(_ app: XCUIApplication, _ name: String) {
    let screenshot = XCTAttachment(screenshot: app.screenshot())
    screenshot.name = name
    screenshot.lifetime = .keepAlways
    add(screenshot)
  }
}
