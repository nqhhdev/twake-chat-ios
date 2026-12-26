import XCTest

final class ReportProblemFlowTests: XCTestCase {
  override func setUp() { continueAfterFailure = false }

  @MainActor func testReportingAProblemOpensTheShareSheetWithAZip() {
    let app = E2EApp.launch()
    signIn(app)
    openSettings(app)
    let row = element(app, "settings.reportProblem")
    XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: Self.timeout))
    for _ in 0..<6 where !row.isHittable { app.swipeUp() }
    tapWhenReady(row, "Report a problem row")
    tapWhenReady(element(app, "reportProblem.share"), "Share report")
    let attached = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", "twake-chat-report")).firstMatch
    XCTAssertTrue(attached.waitForExistence(timeout: Self.timeout), "Share sheet with the zip")
  }
}
