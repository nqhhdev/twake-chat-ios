import Testing

@testable import Domain

struct NotificationClearanceTests {
  @Test func aRedactionNamesTheDeletedEvent() {
    let raw = #"{"type":"m.room.redaction","redacts":"$original"}"#
    #expect(NotificationClearance.parsed(from: raw) == .event("$original"))
  }

  @Test func aRedactionInTheContentNamesTheDeletedEvent() {
    let raw = #"{"type":"m.room.redaction","content":{"redacts":"$original"}}"#
    #expect(NotificationClearance.parsed(from: raw) == .event("$original"))
  }

  @Test func aRedactionWithoutAnIdClearsThePushedEvent() {
    #expect(
      NotificationClearance.parsed(from: #"{"type":"m.room.redaction"}"#) == .pushedEvent)
  }

  @Test func aReceiptClearsTheRoom() {
    #expect(NotificationClearance.parsed(from: #"{"type":"m.receipt"}"#) == .room)
  }

  @Test func aMessageClearsNothing() {
    let raw = #"{"type":"m.room.message","content":{"body":"Hi"}}"#
    #expect(NotificationClearance.parsed(from: raw) == .none)
    #expect(NotificationClearance.parsed(from: "") == .none)
    #expect(
      NotificationClearance.parsed(from: #"{"type":"m.room.redaction","redacts":""}"#)
        == .pushedEvent)
  }
}
