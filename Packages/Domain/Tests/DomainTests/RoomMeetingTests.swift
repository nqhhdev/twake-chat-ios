import Foundation
import Testing

@testable import Domain

struct RoomMeetingTests {
  private static let now = Date(timeIntervalSince1970: 1_000_000)

  private static var meeting: [String: Any] {
    [
      "uid": "u1", "title": "Weekly sync", "start": "2026-03-03T09:00:00Z",
      "end": "2026-03-03T10:00:00Z", "url": "https://calendar.example.org/e/1",
    ]
  }

  private static func state(
    _ content: [String: Any], key: String = "k", type: String = "app.twake.chat.meeting"
  ) -> [String: Any] {
    ["type": type, "state_key": key, "content": content]
  }

  private static func read(_ events: [[String: Any]]) -> [RoomMeetingState] {
    RoomMeetingState.read(events: events)
  }

  private static func message(_ meeting: [String: Any]) -> String {
    let event = ["content": ["msgtype": "m.text", "app.twake.chat.meeting": meeting]]
    return String(decoding: try! JSONSerialization.data(withJSONObject: event), as: UTF8.self)
  }

  private static func object(_ data: Data?) -> NSDictionary? {
    data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary }
  }

  private static func entry(_ key: String, start: TimeInterval?) -> RoomMeeting {
    let card = start.map {
      MeetingCard(
        title: key,
        schedule: .timed(
          start: now.addingTimeInterval($0), end: now.addingTimeInterval($0 + 60)))
    }
    return RoomMeeting(stateKey: key, card: card)
  }

  @Test func anOutdatedReadNeverReplacesANewerOne() async {
    let cards = MeetingCards()
    let newer = [RoomMeetingState(stateKey: "one", content: .pointer(eventId: "$new"))]
    await cards.keep(newer, roomId: "!r:example.org", order: 2)
    await cards.keep(
      [RoomMeetingState(stateKey: "one", content: .pointer(eventId: "$old"))],
      roomId: "!r:example.org", order: 1)
    #expect(await cards.states(roomId: "!r:example.org") == newer)
    await cards.keep([], roomId: "!r:example.org", order: 3)
    #expect(await cards.states(roomId: "!r:example.org").isEmpty)
  }

  @Test func readsPointersAndMeetingsInEitherShape() {
    let states = Self.read([
      Self.state(["event_id": "$a"], key: "a"),
      Self.state(Self.meeting, key: "b"),
      Self.state(["app.twake.chat.meeting": Self.meeting], key: "c"),
    ])

    #expect(states.map(\.stateKey) == ["a", "b", "c"])
    #expect(states[0].content == .pointer(eventId: "$a"))
    #expect(states[1].content == states[2].content)
    guard case .meeting(let card) = states[1].content else {
      Issue.record("not a meeting")
      return
    }
    #expect(card.uid == "u1")
    #expect(card.title == "Weekly sync")
  }

  @Test func skipsRemovedOtherAndMalformedEntries() {
    let states = Self.read([
      Self.state([:]),
      Self.state(["event_id": "$a"], type: "m.room.topic"),
      Self.state(["event_id": "https://example.org"]),
      Self.state(["title": "no dates"]),
    ])

    #expect(states == [])
  }

  @Test func theEncryptedStateHoldsOnlyThePointer() {
    let content = RoomMeetingContent.state(
      eventId: "$a", isEncrypted: true, originalJSON: Self.message(Self.meeting),
      latestEditJSON: nil)

    #expect(Self.object(content) == ["event_id": "$a"])
  }

  @Test func theClearStateHoldsTheMeetingWithoutUnknownKeys() {
    var sent = Self.meeting
    sent["extra"] = "secret"
    let content = RoomMeetingContent.state(
      eventId: "$a", isEncrypted: false, originalJSON: Self.message(sent), latestEditJSON: nil)

    #expect(Self.object(content) == Self.meeting as NSDictionary)
  }

  @Test func anInvalidCardWritesNothing() {
    let content = RoomMeetingContent.state(
      eventId: "$a", isEncrypted: true, originalJSON: Self.message(["title": "x"]),
      latestEditJSON: nil)

    #expect(content == nil)
  }

  @Test func previewShowsTheNextThreeAndTheFullListEndsWithEndedOnes() {
    let meetings = [
      Self.entry("old", start: -1000), Self.entry("older", start: -2000),
      Self.entry("d", start: 400), Self.entry("a", start: 100), Self.entry("c", start: 300),
      Self.entry("b", start: 200), Self.entry("hidden", start: nil),
    ]

    #expect(RoomMeeting.preview(meetings, at: Self.now).map(\.stateKey) == ["a", "b", "c"])
    #expect(
      RoomMeeting.ordered(meetings, at: Self.now).map(\.stateKey)
        == ["a", "b", "c", "d", "hidden", "old", "older"])
  }

  @Test func anAllDayMeetingEndsAfterItsLastDay() {
    let day = Date(timeIntervalSince1970: 86_400)
    let card = MeetingCard(title: "Off", schedule: .allDay(firstDay: day, lastDay: day))

    #expect(!card.isOver(at: day.addingTimeInterval(86_399)))
    #expect(card.isOver(at: day.addingTimeInterval(86_400)))
  }

  @Test func keepsTheNewestHundredByServerTime() {
    let events = (0..<120).map { index in
      var event = Self.state(["event_id": "$\(index)"], key: "\(index)")
      event["origin_server_ts"] = index
      return event
    }

    let states = Self.read(events)

    #expect(states.count == 100)
    #expect(states.first?.stateKey == "119")
    #expect(states.last?.stateKey == "20")
  }

  @Test func associatingIsOfferedOncePerUidAndEvent() {
    let card = Self.card(uid: "u1")

    #expect(RoomMeetingLinks().allowsAssociating(card, eventId: "$a"))
    #expect(!RoomMeetingLinks(uids: ["u1"]).allowsAssociating(card, eventId: "$a"))
    #expect(!RoomMeetingLinks(eventIds: ["$a"]).allowsAssociating(card, eventId: "$a"))
  }

  @Test func aFailedStateReadIsNotADuplicate() async {
    let repository = Stub(states: nil)

    await #expect(throws: RoomMeetingsError.unavailable) {
      try await repository.requireNotAssociated(
        Self.card(uid: "u1"), eventId: "$a", roomId: "!r")
    }
  }

  @Test func aPointerWithTheSameUidIsADuplicate() async {
    let repository = Stub(
      states: [RoomMeetingState(stateKey: "k", content: .pointer(eventId: "$b"))],
      card: Self.card(uid: "u1"))

    await #expect(throws: RoomMeetingsError.duplicate) {
      try await repository.requireNotAssociated(
        Self.card(uid: "u1"), eventId: "$a", roomId: "!r")
    }
  }

  @Test func resolvesAtMostFourAtATimeAndOncePerEvent() async {
    let cards = MeetingCards()
    let gauge = Gauge()
    let card = Self.card(uid: "u1")

    await withTaskGroup(of: Void.self) { group in
      for index in 0..<40 {
        group.addTask {
          _ = await cards.resolve(eventId: "$\(index % 20)", roomId: "!r") {
            await gauge.enter()
            for _ in 0..<20 { await Task.yield() }
            await gauge.leave()
            return .card(card)
          }
        }
      }
    }

    #expect(await gauge.peak <= MeetingCards.resolveLimit)
    #expect(await gauge.total == 20)
    #expect(await cards.card(eventId: "$0", roomId: "!r") == card)
  }

  @Test func aRedactionOrEditSeenInTheChatReplacesTheKeptCard() async {
    let cards = MeetingCards()
    await cards.keep(Self.card(uid: "u1"), eventId: "$a", roomId: "!r")

    await cards.note([Self.item(body: .text("x"), isEdited: false, card: nil)], roomId: "!r")
    #expect(await cards.card(eventId: "$a", roomId: "!r") != nil)

    let edited = Self.card(uid: "u2")
    await cards.note([Self.item(body: .text("x"), isEdited: true, card: edited)], roomId: "!r")
    #expect(await cards.card(eventId: "$a", roomId: "!r") == edited)

    await cards.note([Self.item(body: .redacted, isEdited: false, card: nil)], roomId: "!r")
    #expect(await cards.card(eventId: "$a", roomId: "!r") == nil)
  }

  @Test func aFailedRereadKeepsTheCard() async {
    let cards = MeetingCards()
    let card = Self.card(uid: "u1")
    await cards.keep(card, eventId: "$a", roomId: "!r")

    _ = await cards.reread(eventId: "$a", roomId: "!r") { .failed }
    #expect(await cards.card(eventId: "$a", roomId: "!r") == card)

    _ = await cards.reread(eventId: "$a", roomId: "!r") { .unavailable }
    #expect(await cards.card(eventId: "$a", roomId: "!r") == nil)
  }

  private static func item(
    body: TimelineMessage.Body, isEdited: Bool, card: MeetingCard?
  ) -> TimelineItem {
    let message = TimelineMessage(
      eventId: "$a", senderId: "@a:x", senderName: "A", isOwn: false, date: now, body: body,
      isEdited: isEdited, meeting: card)
    return TimelineItem(id: "1", kind: .message(message))
  }

  private static func card(uid: String) -> MeetingCard {
    MeetingCard(title: "x", schedule: .timed(start: now, end: now), uid: uid)
  }
}

private actor Gauge {
  private var running = 0
  private(set) var peak = 0
  private(set) var total = 0

  func enter() {
    running += 1
    total += 1
    peak = max(peak, running)
  }

  func leave() {
    running -= 1
  }
}

private struct Stub: RoomMeetingsRepository {
  let states: [RoomMeetingState]?
  var card: MeetingCard?

  func meetingStates(roomId: String) async -> [RoomMeetingState]? { states }
  func knownMeetingStates(roomId: String) async -> [RoomMeetingState] { states ?? [] }
  func knownMeetingCard(eventId: String, roomId: String) async -> MeetingCard? { card }
  func readMeeting(eventId: String, roomId: String) async -> MeetingRead {
    card.map(MeetingRead.card) ?? .undecrypted
  }
  func rereadMeetingCard(eventId: String, roomId: String) async -> MeetingRead { .failed }
  func followMeeting(eventId: String, roomId: String) async -> AsyncStream<MeetingRead> {
    AsyncStream { $0.finish() }
  }
  func canManageMeetings(roomId: String) async -> Bool { true }
  func associateMeeting(eventId: String, roomId: String) async throws(RoomMeetingsError) {}
  func removeMeeting(stateKey: String, roomId: String) async throws(RoomMeetingsError) {}
}
