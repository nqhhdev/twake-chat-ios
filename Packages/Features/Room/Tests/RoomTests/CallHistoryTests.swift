import Domain
import Foundation
import RoomTestSupport
import Testing

@testable import Room

struct CallHistoryTests {
  private static var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
  }

  private static func date(day: Int, hour: Int) -> Date {
    calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
  }

  private static func record(
    id: UUID = UUID(), roomId: String, title: String, ended: Date, started: Date? = nil,
    outcome: CallHistoryOutcome = .outgoing, eventId: String? = nil
  ) -> CallHistoryRecord {
    CallHistoryRecord(
      id: id, roomId: roomId, title: title, startedAt: started ?? ended.addingTimeInterval(-120),
      endedAt: ended, outcome: outcome, hasVideo: true, eventId: eventId)
  }

  @Test func recentCallsAreNewestFirst() {
    let older = Self.record(roomId: "!a", title: "Alice", ended: Self.date(day: 1, hour: 9))
    let newer = Self.record(roomId: "!b", title: "Bob", ended: Self.date(day: 1, hour: 15))
    let listed = CallHistoryList.recent([older, newer])
    #expect(listed.map(\.title) == ["Bob", "Alice"])
  }

  @Test func recentCallsKeepTheLimitAndDropTheOldest() {
    let records = (0..<60).map { index in
      Self.record(
        roomId: "!\(index)", title: "\(index)",
        ended: Self.date(day: 1, hour: 0).addingTimeInterval(TimeInterval(index)))
    }
    let listed = CallHistoryList.recent(records, limit: 50)
    #expect(listed.count == 50)
    #expect(listed.first?.title == "59")
    #expect(listed.last?.title == "10")
  }

  @Test func aRepeatedCallReplacesTheStoredOne() {
    let id = UUID()
    let first = Self.record(id: id, roomId: "!a", title: "Alice", ended: Self.date(day: 1, hour: 9))
    let ended = Self.date(day: 1, hour: 10)
    let second = Self.record(
      id: id, roomId: "!a", title: "Alice", ended: ended, outcome: .incoming)
    let listed = CallHistoryList.remembering([first], second)
    #expect(listed.count == 1)
    #expect(listed[0].outcome == .incoming)
    #expect(listed[0].endedAt == ended)
  }

  @Test func theSameRingIsStoredOnce() {
    let first = Self.record(
      roomId: "!a", title: "Alice", ended: Self.date(day: 1, hour: 9), outcome: .declined,
      eventId: "$ring")
    let second = Self.record(
      roomId: "!a", title: "Alice", ended: Self.date(day: 1, hour: 9), outcome: .declined,
      eventId: "$ring")
    #expect(CallHistoryList.remembering([first], second).count == 1)
  }

  @Test func aFileStoreListsWhatItSaved() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let store = CallHistoryFileStore(fileURL: folder.appending(path: "records.json"))
    defer { try? FileManager.default.removeItem(at: folder) }
    let older = Self.record(roomId: "!a", title: "Alice", ended: Self.date(day: 1, hour: 9))
    let newer = Self.record(roomId: "!b", title: "Bob", ended: Self.date(day: 2, hour: 9))
    store.remember(older)
    store.remember(newer)
    let reloaded = CallHistoryFileStore(fileURL: store.fileURL)
    #expect(CallHistoryList.recent(reloaded.records()).map(\.title) == ["Bob", "Alice"])
  }

  @Test func recentsGroupCallsToTheSameRoomOnTheSameDay() {
    let morning = Self.record(roomId: "!a", title: "Alice", ended: Self.date(day: 1, hour: 9))
    let afternoon = Self.record(roomId: "!a", title: "Alice", ended: Self.date(day: 1, hour: 15))
    let other = Self.record(roomId: "!b", title: "Bob", ended: Self.date(day: 1, hour: 12))
    let next = Self.record(roomId: "!a", title: "Alice", ended: Self.date(day: 2, hour: 9))
    let groups = CallHistoryGrouping.groups(
      [morning, other, afternoon, next], calendar: Self.calendar)
    #expect(groups.map(\.title) == ["Alice", "Alice", "Bob"])
    #expect(groups.map(\.count) == [1, 2, 1])
    #expect(groups.map(\.roomId) == ["!a", "!a", "!b"])
    #expect(groups[0].latest.endedAt == Self.date(day: 2, hour: 9))
    #expect(groups[1].latest.endedAt == Self.date(day: 1, hour: 15))
  }
}

@MainActor
@Suite(.serialized)
struct CallHistoryRecordingTests {
  private final class FakeSession: CallWidgetSession, @unchecked Sendable {
    let url = URL(string: "https://call.example.org/room")!
    let userId = "@me:example.org"
    let widgetId: String? = nil
    func messagesToWidget() async -> AsyncStream<String> { AsyncStream { $0.finish() } }
    func receiveFromWidget(_ message: String) async {}
    func end() async {}
  }

  private final class MemoryStore: CallHistoryStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [CallHistoryRecord] = []

    func records() -> [CallHistoryRecord] {
      lock.lock()
      defer { lock.unlock() }
      return stored
    }

    func remember(_ record: CallHistoryRecord) {
      lock.lock()
      defer { lock.unlock() }
      stored = CallHistoryList.remembering(stored, record)
    }
  }

  @Test func endingACallStoresItForTheRecentList() async {
    let store = MemoryStore()
    let center = CallCenter(history: store)
    let call = ActiveCall(session: FakeSession(), title: "Alice")
    await center.start(call, roomId: "!room", system: nil)
    await center.end()
    let listed = CallHistoryList.recent(center.recentCalls())
    #expect(listed.count == 1)
    #expect(listed[0].roomId == "!room")
    #expect(listed[0].title == "Alice")
    #expect(listed[0].outcome == .outgoing)
    #expect(listed[0].hasVideo)
    #expect(listed[0].endedAt >= listed[0].startedAt)
  }

  @Test func anIncomingCallThatNeverConnectsIsMissed() async {
    let store = MemoryStore()
    let center = CallCenter(history: store)
    await center.start(
      ActiveCall(session: FakeSession(), title: "Alice"), roomId: "!room", system: nil,
      outcome: .incoming)
    await center.end()
    #expect(CallHistoryList.recent(store.records()).map(\.outcome) == [.missed])
  }

  @Test func aJoinedIncomingCallStaysIncoming() async {
    let store = MemoryStore()
    let center = CallCenter(history: store)
    let call = ActiveCall(session: FakeSession(), title: "Alice")
    await center.start(call, roomId: "!room", system: nil, outcome: .incoming)
    let joined = #"{"api":"fromWidget","action":"io.element.join","data":{}}"#
    await center.fromWidget(joined, callId: call.id)
    await center.end()
    #expect(CallHistoryList.recent(store.records()).map(\.outcome) == [.incoming])
  }

  @Test func aDeclinedRingIsListedOnce() {
    let store = MemoryStore()
    let center = CallCenter(history: store)
    let ring = CallRing(
      roomId: "!room", eventId: "$ring", roomName: "Alice", isVoice: true,
      expiresAt: Date().addingTimeInterval(30))
    center.noteRing(ring, outcome: .declined)
    center.noteRing(ring, outcome: .declined)
    let listed = CallHistoryList.recent(center.recentCalls())
    #expect(listed.count == 1)
    #expect(listed[0].outcome == .declined)
    #expect(!listed[0].hasVideo)
    #expect(listed[0].title == "Alice")
  }
}
