import Domain
import XCTest

final class MentionSuggestionsPerformanceTests: XCTestCase {
  func testAHundredKeystrokesOverFiveThousandMembers() {
    let directory = MemberDirectory(
      (0..<5000).map {
        RoomMember(
          id: "@member\($0):example.org", displayName: "Élodie Nguyễn \($0)", membership: .joined)
      })
    let queries = ["", "e", "el", "nguyen 49", "member499", "nobody"]
    var found = 0
    measure(metrics: [XCTClockMetric()]) {
      found = 0
      for keystroke in 0..<100 {
        found += directory.suggestions(queries[keystroke % queries.count], limit: 6).count
      }
    }
    XCTAssertGreaterThan(found, 0)
  }
}
