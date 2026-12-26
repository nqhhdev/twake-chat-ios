import XCTest

final class ReportProblemFlowTests: XCTestCase {
  override func setUp() { continueAfterFailure = false }

  @MainActor func testReportingAProblemOpensTheShareSheetWithAZip() throws {
    let app = E2EApp.launch()
    signIn(app)
    openSettings(app)
    let row = element(app, "settings.reportProblem")
    XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: Self.timeout))
    for _ in 0..<6 where !row.isHittable { app.swipeUp() }
    tapWhenReady(row, "Report a problem row")
    for stale in reportArchives() { try FileManager.default.removeItem(at: stale) }
    tapWhenReady(element(app, "reportProblem.share"), "Share report")
    XCTAssertTrue(
      element(app, "ActivityListView").waitForExistence(timeout: Self.timeout), "Share sheet")
    let archive = try XCTUnwrap(reportArchives().first, "The zip behind the share sheet")
    let bytes = try Data(contentsOf: archive)
    XCTAssertTrue(bytes.starts(with: Data("PK".utf8)), "A zip")
    for entry in ["description.txt", "versions.txt"] {
      XCTAssertNotNil(bytes.range(of: Data("twake-chat-report/\(entry)".utf8)), entry)
    }
  }

  private func reportArchives() -> [URL] {
    let containers = URL(fileURLWithPath: NSHomeDirectory()).deletingLastPathComponent()
    let apps =
      (try? FileManager.default.contentsOfDirectory(
        at: containers, includingPropertiesForKeys: nil)) ?? []
    return
      apps
      .map { $0.appendingPathComponent("tmp/problem-report/twake-chat-report.zip") }
      .filter { FileManager.default.fileExists(atPath: $0.path) }
  }
}
