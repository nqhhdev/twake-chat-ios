import Testing

@testable import AppShared

struct NotificationCleanupTests {
  private let room = [
    ShownNotification(identifier: "n1", roomId: "!a:b", eventId: "$gone", userId: "@me:a"),
    ShownNotification(identifier: "n2", roomId: "!a:b", eventId: "$stay", userId: "@me:a"),
    ShownNotification(identifier: "n3", roomId: "!other:b", eventId: "$else", userId: "@other:b"),
  ]

  @Test func deletingAnEventCancelsThatNotificationOnly() async {
    let center = FakeDelivered(notes: room)
    await NotificationCleanup.apply(.event("$gone"), to: center)
    #expect(await center.removed == ["n1"])
    #expect(await center.delivered().map(\.identifier) == ["n2", "n3"])
  }

  @Test func deletingAnEventAlsoMatchesTheNotificationIdentifier() {
    let ids = NotificationCleanup.identifiers(
      removing: .event("$gone"),
      from: [ShownNotification(identifier: "$gone", roomId: "!a:b", eventId: nil, userId: nil)])
    #expect(ids == ["$gone"])
  }

  @Test func markingARoomReadCancelsThatRoomsNotifications() async {
    let center = FakeDelivered(notes: room)
    await NotificationCleanup.apply(.room("!a:b"), to: center)
    #expect(await center.removed == ["n1", "n2"])
    #expect(await center.delivered().map(\.identifier) == ["n3"])
  }

  @Test func anAccountReadClearsOnlyThatAccount() async {
    let center = FakeDelivered(notes: room)
    await NotificationCleanup.apply(.account("@me:a"), to: center)
    #expect(await center.removed == ["n1", "n2"])
    #expect(await center.delivered().map(\.identifier) == ["n3"])
  }

  @Test func anEmptyTargetRemovesNothing() {
    #expect(NotificationCleanup.identifiers(removing: .event(""), from: room).isEmpty)
    #expect(NotificationCleanup.identifiers(removing: .room(""), from: room).isEmpty)
    #expect(NotificationCleanup.identifiers(removing: .account(""), from: room).isEmpty)
  }

  @Test func aCountOnlyReadOfARoomClearsThatRoom() {
    #expect(
      NotificationCleanup.removalWhenReadElsewhere(
        eventId: nil, roomId: "!a:b", userId: "@me:a", unreadCount: 0) == .room("!a:b"))
  }

  @Test func aCountOnlyReadWithoutARoomClearsThatAccount() {
    #expect(
      NotificationCleanup.removalWhenReadElsewhere(
        eventId: nil, roomId: nil, userId: "@me:a", unreadCount: 0) == .account("@me:a"))
  }

  @Test func aPushThatStillNamesAnEventIsNotARead() {
    #expect(
      NotificationCleanup.removalWhenReadElsewhere(
        eventId: "$e", roomId: "!a:b", userId: "@me:a", unreadCount: 0) == nil)
    #expect(
      NotificationCleanup.removalWhenReadElsewhere(
        eventId: nil, roomId: "!a:b", userId: "@me:a", unreadCount: 2) == nil)
  }

  @Test func theRoomIdIsReadFromTheThreadWhenThePayloadOmitsIt() {
    let note = ShownNotification(
      identifier: "n", threadIdentifier: "!a:b", userInfo: ["event_id": "$e"])
    #expect(note.roomId == "!a:b")
    #expect(note.eventId == "$e")
  }
}

private actor FakeDelivered: DeliveredNotifications {
  private var notes: [ShownNotification]
  private(set) var removed: [String] = []

  init(notes: [ShownNotification]) { self.notes = notes }

  func delivered() async -> [ShownNotification] { notes }

  func remove(identifiers: [String]) async {
    removed = identifiers
    notes.removeAll { identifiers.contains($0.identifier) }
  }
}
