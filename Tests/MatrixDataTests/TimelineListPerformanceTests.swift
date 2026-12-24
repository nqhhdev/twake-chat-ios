import Domain
import XCTest

@testable import MatrixData

final class TimelineListPerformanceTests: XCTestCase {
  func testAHundredSingleItemDiffsOnTwoThousandItems() {
    let items: [TimelineItem?] = (0..<2000).map { TimelineListTests.message("\($0)") }
    var passed = 0
    measure(metrics: [XCTClockMetric()]) {
      var list = TimelineList()
      _ = list.apply([.append(items)])
      passed = 0
      for step in 0..<100 {
        let item = TimelineListTests.message("\(step)", readCount: 1)
        passed += list.apply([.set(index: step, item)]).changed.count
      }
    }
    XCTAssertEqual(passed, 100)
  }
}
