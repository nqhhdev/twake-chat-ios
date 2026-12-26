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

  private static func read(_ events: [[String: Any]]) -> [RoomMeetingState]? {
    RoomMeetingState.read(roomState: try! JSONSerialization.data(withJSONObject: events))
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

  @Test func readsPointersAndMeetingsInEitherShape() throws {
    let states = try #require(
      Self.read([
        Self.state(["event_id": "$a"], key: "a"),
        Self.state(Self.meeting, key: "b"),
        Self.state(["app.twake.chat.meeting": Self.meeting], key: "c"),
      ]))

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
    #expect(RoomMeetingState.read(roomState: Data("{}".utf8)) == nil)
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

  @Test func associatingIsOfferedOncePerUidAndOnlyWithTheRight() {
    let card = MeetingCard(
      title: "x", schedule: .timed(start: Self.now, end: Self.now), uid: "u1")

    #expect(RoomMeetingLinks(canManage: true).allowsAssociating(card, eventId: "$a"))
    #expect(!RoomMeetingLinks(canManage: false).allowsAssociating(card, eventId: "$a"))
    #expect(!RoomMeetingLinks(canManage: true, uids: ["u1"]).allowsAssociating(card, eventId: "$a"))
    #expect(
      !RoomMeetingLinks(canManage: true, eventIds: ["$a"]).allowsAssociating(card, eventId: "$a"))
  }
}
