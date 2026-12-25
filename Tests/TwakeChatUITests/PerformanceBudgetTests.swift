import DesignSystem
import XCTest

final class PerformanceBudgetTests: XCTestCase {
  override func setUp() { continueAfterFailure = false }

  private static var options: XCTMeasureOptions {
    let options = XCTMeasureOptions()
    options.iterationCount = 5
    return options
  }

  @MainActor func testColdLaunchTime() {
    measure(metrics: [XCTApplicationLaunchMetric()], options: Self.options) {
      let app = XCUIApplication()
      app.launchEnvironment["IS_RUNNING_E2E_TESTS"] = "1"
      app.launchEnvironment["E2E_SKIP_SESSION_PROMPT"] = "1"
      app.launchEnvironment["E2E_HOMESERVER"] = E2EConfig.homeserver
      app.launch()
    }
  }

  @MainActor func testTimelineScrollHitches() {
    let app = E2EApp.launch()
    signIn(app)
    openRoom(app, named: ProcessInfo.processInfo.environment["E2E_HISTORY_ROOM"] ?? "E2E History")
    measureScrollingThroughTheHistory(app, oldest: "History 1")
  }

  @MainActor func testMediaTimelineScrollHitches() throws {
    let room = ProcessInfo.processInfo.environment["E2E_MEDIA_ROOM"]
    try XCTSkipIf(room == nil, "scripts/test.sh perf seeds the media room")
    let app = E2EApp.launch()
    signIn(app)
    openRoom(app, named: room ?? "")
    measureScrollingThroughTheHistory(app, oldest: "Picture 1")
  }

  @MainActor private func measureScrollingThroughTheHistory(
    _ app: XCUIApplication, oldest: String
  ) {
    let timeline = app.scrollViews.firstMatch
    XCTAssertTrue(timeline.waitForExistence(timeout: Self.timeout), "Timeline")
    let first = app.staticTexts.matching(
      NSPredicate(
        format: "label == %@ OR label BEGINSWITH %@ OR label BEGINSWITH %@", oldest,
        oldest + ",", oldest + "\n")
    ).firstMatch
    var loadingSwipes = 0
    while !first.exists, loadingSwipes < 600 {
      timeline.swipeDown(velocity: .fast)
      loadingSwipes += 1
    }
    XCTAssertTrue(first.exists, "\(oldest) after \(loadingSwipes) swipes")
    let options = Self.options
    let swipes = max(1, loadingSwipes / (options.iterationCount + 1))
    measure(metrics: [XCTOSSignpostMetric.scrollDecelerationMetric], options: options) {
      for _ in 0..<swipes { timeline.swipeUp(velocity: .fast) }
    }
  }

  @MainActor func testChatListScrollHitches() {
    let app = E2EApp.launch()
    signIn(app)
    let list = app.collectionViews.firstMatch
    XCTAssertTrue(list.waitForExistence(timeout: Self.timeout), "Chat list")
    let options = Self.options
    options.invocationOptions = [.manuallyStop]
    measure(metrics: [XCTOSSignpostMetric.scrollDecelerationMetric], options: options) {
      list.swipeUp(velocity: .fast)
      stopMeasuring()
      list.swipeDown(velocity: .fast)
    }
  }
}
