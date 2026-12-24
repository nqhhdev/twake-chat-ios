import Domain
import Foundation
import Testing

@testable import MatrixData

struct IndexRecorderTests {
  private final class Location: @unchecked Sendable {
    private let lock = NSLock()
    private var isLocked = false
    let url = FileManager.default.temporaryDirectory.appending(
      path: "index-recorder-\(UUID().uuidString).sqlite3")

    func setLocked(_ locked: Bool) { lock.withLock { isLocked = locked } }

    var value: MessageIndex.Location? {
      lock.withLock {
        isLocked ? nil : MessageIndex.Location(userId: "@me:example.org", url: url)
      }
    }
  }

  private func item(_ id: String, _ body: TimelineMessage.Body) -> TimelineItem {
    TimelineItem(
      id: id,
      kind: .message(
        TimelineMessage(
          eventId: "$\(id)", senderId: "@bob:example.org", senderName: "Bob", isOwn: false,
          date: Date(timeIntervalSince1970: 1), body: body, sendState: .sent)))
  }

  private func setUp(limit: Int = IndexRecorder.memoryLimit) -> (
    IndexRecorder, MessageIndex, Location
  ) {
    let location = Location()
    let index = MessageIndex(location: { location.value })
    return (IndexRecorder(index: index, limit: limit), index, location)
  }

  private func count(_ word: String, in index: MessageIndex) async -> Int {
    await index.search(word, roomId: nil).count
  }

  @Test func editsAndRedactionsOfTheChangedItemsReachTheIndex() async {
    let (recorder, index, _) = setUp()
    var list = TimelineList()
    func apply(_ diff: ListDiff<TimelineItem?>) async {
      await recorder.record(roomId: "!a", items: list.apply([diff]).changed)
    }
    await apply(.append([item("1", .text("apple")), item("2", .text("banana"))]))
    await apply(.set(index: 0, item("1", .text("cherry"))))
    await apply(.set(index: 1, item("2", .redacted)))
    #expect(await count("apple", in: index) == 0)
    #expect(await count("cherry", in: index) == 1)
    #expect(await count("banana", in: index) == 0)
  }

  @Test func aWriteThatFailsIsRetriedWithTheNextChange() async {
    let (recorder, index, location) = setUp()
    await recorder.record(roomId: "!a", items: [item("1", .text("apple"))])
    location.setLocked(true)
    await recorder.record(roomId: "!a", items: [item("1", .redacted), item("2", .text("banana"))])
    location.setLocked(false)
    await recorder.record(roomId: "!a", items: [item("3", .text("cherry"))])
    #expect(await count("apple", in: index) == 0)
    #expect(await count("banana", in: index) == 1)
    #expect(await count("cherry", in: index) == 1)
  }

  @Test func theMemoryOfRecordedEventsIsBounded() async {
    let (recorder, index, _) = setUp(limit: 10)
    for number in 0..<35 {
      await recorder.record(roomId: "!a", items: [item("\(number)", .text("word\(number)"))])
      #expect(await recorder.recorded.count <= 10)
    }
    #expect(await count("word0", in: index) == 1)
  }
}
