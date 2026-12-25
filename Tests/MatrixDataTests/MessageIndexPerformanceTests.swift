import Foundation
import XCTest

@testable import MatrixData

final class MessageIndexPerformanceTests: XCTestCase {
  func testRecordingFiveThousandMessages() throws {
    let entries = (0..<5000).map {
      MessageIndex.Entry(
        eventId: "$\($0)", roomId: "!room\($0 % 20)", senderId: "@bob:example.org",
        senderName: "Bob", date: Date(timeIntervalSince1970: Double($0)),
        text: "Message \($0) about the quarterly report")
    }
    let folder = FileManager.default.temporaryDirectory.appending(
      path: "message-index-performance-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    measure(metrics: [XCTClockMetric(), XCTMemoryMetric()]) {
      let location = MessageIndex.Location(
        userId: "@me:example.org", url: folder.appending(path: "\(UUID().uuidString).sqlite3"))
      let index = MessageIndex(location: { location })
      let recorded = expectation(description: "Recorded")
      Task {
        let isRecorded = await index.record(entries)
        XCTAssertTrue(isRecorded)
        recorded.fulfill()
      }
      wait(for: [recorded], timeout: 60)
    }
  }
}
