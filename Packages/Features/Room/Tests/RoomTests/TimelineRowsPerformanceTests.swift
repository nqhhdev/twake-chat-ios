import Domain
import Foundation
import XCTest

@testable import Room

final class TimelineRowsPerformanceTests: XCTestCase {
  func testRowsFromTwoThousandItems() {
    let items = (0..<2000).map(Self.item)
    var rows = 0
    measure(metrics: [XCTClockMetric(), XCTMemoryMetric()]) {
      rows = TimelineRows.rows(from: items).count
    }
    XCTAssertGreaterThan(rows, 0)
    XCTAssertLessThan(rows, items.count)
  }

  private static func item(_ index: Int) -> TimelineItem {
    let date = Date(timeIntervalSince1970: 1_700_000_000 + Double(index) * 20)
    if index % 200 == 0 {
      return TimelineItem(id: "day-\(index)", kind: .dayDivider(date))
    }
    if index % 50 < 4 {
      return TimelineItem(id: "notice-\(index)", kind: .stateNotice("Bob joined the chat"))
    }
    let isPicture = index % 40 >= 20 && index % 40 < 26
    let message = TimelineMessage(
      eventId: "$\(index)", senderId: "@user\(index / 7 % 3):example.org", senderName: "Bob",
      isOwn: false, date: date,
      body: isPicture ? .image(caption: nil) : .text("Message \(index)"),
      media: isPicture ? MediaReference(source: "mxc://example.org/\(index)") : nil)
    return TimelineItem(id: "\(index)", kind: .message(message))
  }
}
