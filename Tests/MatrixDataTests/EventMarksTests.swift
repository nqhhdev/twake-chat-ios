import Domain
import Foundation
import Testing

@testable import MatrixData

struct EventMarksTests {
  private static let link = "https://visio.other.test/abc-defg-hij"

  private final class Reads: @unchecked Sendable {
    private let lock = NSLock()
    private var total = 0
    var json: String?

    init(json: String?) { self.json = json }

    var count: Int { lock.withLock { total } }

    func read() -> String? {
      lock.withLock {
        total += 1
        return json
      }
    }
  }

  private static func json(_ body: String, extra: String) -> String {
    #"{"type":"m.room.message","content":{"msgtype":"m.text","body":"\#(body)",\#(extra)}}"#
  }

  private func map(
    _ body: String, isEdited: Bool = false, eventId: String? = "$1", reads: Reads,
    marks: EventMarks
  ) -> TimelineMessage? {
    TimelineItemMapper.message(
      from: .init(
        isRemote: true,
        eventOrTransactionId: eventId.map { .eventId(eventId: $0) }
          ?? .transactionId(transactionId: "t1"),
        sender: "@a:x", senderProfile: .unavailable, forwarder: nil, forwarderProfile: nil,
        isOwn: false, isEditable: false,
        content: .msgLike(
          content: .init(
            kind: .message(
              content: .init(
                msgType: .text(content: .init(body: body, formatted: nil)), body: body,
                isEdited: isEdited, mentions: nil)),
            inReplyTo: nil, threadRoot: nil, threadSummary: nil)),
        reactions: [], eventTypeRaw: "m.room.message", timestamp: 0, localSendState: nil,
        editSendState: nil, redactionSendState: nil, redactionReason: nil, localCreatedAt: nil,
        readReceipts: [:], origin: nil, canBeRepliedTo: true,
        lazyProvider: .init(noHandle: .init())),
      ownUserId: "@me:x", marks: marks)
  }

  private func marks(_ reads: Reads) -> EventMarks {
    EventMarks(originalJSON: { _ in reads.read() }, latestEditJSON: { _ in nil })
  }

  @Test(arguments: [
    "hello there everyone", "see https://example.org/a-page for more",
    "a long story that happens to end at 10:30 but is far too long to be the line the web client posts when a call starts",
    "first line\nat 10:30",
  ])
  func anOrdinaryMessageReadsNoJSON(_ body: String) {
    let reads = Reads(json: Self.json(body, extra: #""call_url":"x""#))
    #expect(map(body, reads: reads, marks: marks(reads))?.call == nil)
    #expect(reads.count == 0)
  }

  @Test func aLinkOnAnyMeetServerIsReadOncePerEvent() {
    let body = "Has started a video call \(Self.link)"
    let reads = Reads(json: Self.json(body, extra: #""call_url":"\#(Self.link)""#))
    let marks = marks(reads)
    for _ in 0..<10 {
      #expect(map(body, reads: reads, marks: marks)?.call == .link(Self.link))
    }
    #expect(reads.count == 1)
  }

  @Test(arguments: [
    "Meeting started at 05:07 PM", "Meeting started at 14:32", "Reunión iniciada a las 17:07",
    "Réunion démarrée à 14 h 32", "Cuộc họp bắt đầu lúc 05:07 CH", "Встреча началась в 14:32",
    "Besprechung um 14:32 gestartet", "Riunione iniziata alle 14.32",
  ])
  func theWebsCallThreadRootIsStillFound(_ body: String) {
    let reads = Reads(json: Self.json(body, extra: #""app.twake.chat.call_thread":{}"#))
    #expect(map(body, reads: reads, marks: marks(reads))?.call == .threadRoot)
  }

  @Test func anEditedCallMessageKeepsItsCardWithoutTheLinkInItsText() {
    let reads = Reads(json: Self.json("old", extra: #""call_url":"\#(Self.link)""#))
    let message = map("edited words", isEdited: true, reads: reads, marks: marks(reads))
    #expect(message?.call == .link(Self.link))
  }

  @Test func aLocalEchoWithoutJSONIsReadAgainOnceItHasOne() {
    let body = "Has started a video call \(Self.link)"
    let reads = Reads(json: nil)
    let marks = marks(reads)
    #expect(map(body, reads: reads, marks: marks)?.call == nil)
    reads.json = Self.json(body, extra: #""call_url":"\#(Self.link)""#)
    #expect(map(body, reads: reads, marks: marks)?.call == .link(Self.link))
    #expect(reads.count == 2)
  }

  private static func meetingJSON(_ title: String) -> String {
    #"{"type":"m.room.message","content":{"msgtype":"m.text","body":"📅 x","app.twake.chat.meeting":{"title":"\#(title)","start":"2026-03-03T09:00:00Z","end":"2026-03-03T10:00:00Z"}}}"#
  }

  @Test func aMeetingIsReadOncePerEvent() {
    let reads = Reads(json: Self.meetingJSON("Sync"))
    let marks = marks(reads)
    for _ in 0..<10 {
      #expect(map("📅 standup", reads: reads, marks: marks)?.meeting?.title == "Sync")
    }
    #expect(reads.count == 1)
  }

  @Test func anEditedMeetingIsReadAgainOnlyWhenTheEditChanges() {
    let reads = Reads(json: Self.meetingJSON("Sync"))
    let edits = Reads(json: nil)
    let marks = EventMarks(
      originalJSON: { _ in reads.read() }, latestEditJSON: { _ in edits.read() })
    #expect(map("📅 standup", reads: reads, marks: marks)?.meeting?.title == "Sync")

    edits.json =
      #"{"content":{"m.new_content":{"msgtype":"m.text","body":"x","app.twake.chat.meeting":{"title":"Moved","start":"2026-03-03","end":"2026-03-04"}}}}"#
    let edited = {
      self.map("moved now", isEdited: true, reads: reads, marks: marks)?.meeting?.title
    }
    #expect(edited() == "Moved")
    let readsAfterTheEdit = reads.count
    for _ in 0..<3 {
      #expect(edited() == "Moved")
    }
    #expect(reads.count == readsAfterTheEdit)
  }

  @Test func aTextWithoutTheCalendarMarkReadsNoMeeting() {
    let reads = Reads(json: Self.meetingJSON("Sync"))
    #expect(map("see https://x.test/e", reads: reads, marks: marks(reads))?.meeting == nil)
    #expect(reads.count == 0)
  }
}
