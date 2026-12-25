import Domain
import XCTest

final class MentionSuggestionsPerformanceTests: XCTestCase {
  func testAHundredWorstKeystrokesOverFiveThousandMembers() {
    let directory = MemberDirectory(
      (0..<5000).map {
        RoomMember(
          id: "@member\($0):example.org", displayName: "Élodie Nguyễn \($0)", membership: .joined)
      })
    var found = 0
    measure(metrics: [XCTClockMetric()]) {
      found = 0
      for _ in 0..<100 {
        found += directory.suggestions("Élodie Nguyễn 9999x", limit: 6).count
      }
    }
    XCTAssertEqual(found, 0)
  }
}
