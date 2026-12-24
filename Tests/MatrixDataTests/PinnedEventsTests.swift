import Domain
import Foundation
import Testing

@testable import MatrixData

struct PinnedEventsTests {
  private func item(_ id: String, body: TimelineMessage.Body = .text("hi")) -> TimelineItem {
    TimelineItem(
      id: id,
      kind: .message(
        TimelineMessage(
          eventId: id, senderId: "@b:example.org", senderName: "Bob", isOwn: false,
          date: Date(timeIntervalSince1970: 0), body: body)))
  }

  @Test func pinsFollowThePinOrderNotTheTimelineOrder() {
    let pins = PinnedEvents.messages(
      in: [item("$a"), item("$b"), item("$c")], pinned: ["$c", "$a", "$b"])
    #expect(pins.map(\.eventId) == ["$c", "$a", "$b"])
  }

  @Test func aPinThatDidNotLoadLeavesTheOthers() {
    let pins = PinnedEvents.messages(in: [item("$a"), item("$c")], pinned: ["$a", "$b", "$c"])
    #expect(pins.map(\.eventId) == ["$a", "$c"])
  }

  @Test func redactedAndUnpinnedMessagesAreDropped() {
    let pins = PinnedEvents.messages(
      in: [item("$a", body: .redacted), item("$b"), item("$c")], pinned: ["$a", "$b"])
    #expect(pins.map(\.eventId) == ["$b"])
  }
}
