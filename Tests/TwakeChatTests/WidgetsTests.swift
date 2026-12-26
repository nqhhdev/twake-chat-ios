import AppShared
import Domain
import Foundation
import MatrixData
import Testing

@testable import TwakeChat

private func summary(
  _ id: String, at time: Double, unread: Int = 0, isFavourite: Bool = false,
  isMuted: Bool = false, isInvite: Bool = false
) -> RoomSummary {
  RoomSummary(
    id: id, name: "Room \(id)", lastMessageText: "hello", lastMessageSender: "Bob",
    lastActivity: Date(timeIntervalSince1970: time), lastMessageKind: .text, unreadCount: unread,
    isInvite: isInvite, isFavourite: isFavourite, isDirect: true, isMuted: isMuted)
}

struct WidgetRoomsTests {
  @Test func picksTheThreeNewestUnreadRoomsAndTheFavourites() async {
    let rooms = [
      summary("!a", at: 1, unread: 1), summary("!b", at: 5, unread: 2),
      summary("!c", at: 4, unread: 3, isMuted: true), summary("!d", at: 3, unread: 1),
      summary("!e", at: 2, unread: 1), summary("!f", at: 9, isFavourite: true),
      summary("!g", at: 8, unread: 1, isInvite: true), summary("!b", at: 5, unread: 2),
    ]
    let account = await WidgetRooms.account(
      slot: .legacy, userId: "@alice:b", rooms: rooms,
      favourites: [summary("!old", at: 0, unread: 9, isFavourite: true)], avatar: { _ in nil })
    #expect(account.rooms.map(\.id) == ["!b", "!d", "!e"])
    #expect(account.favourites.map(\.id) == ["!f", "!old"])
    #expect(account.unreadTotal == RoomSummary.appBadge(for: rooms))
    #expect(account.rooms.first?.preview == "hello")
  }
}

@MainActor
struct WidgetsRemovalTests {
  private let directory = FileManager.default.temporaryDirectory.appending(
    path: "widgets-283-\(UUID().uuidString)", directoryHint: .isDirectory)

  private func widgets(_ registry: AccountRegistry) throws -> (Widgets, WidgetSnapshotStore) {
    let store = WidgetSnapshotStore(containerURL: directory)
    let account = WidgetSnapshot.Account(
      slot: AccountSlot.legacy.id, userId: "@alice:a", unreadTotal: 3,
      rooms: [WidgetSnapshot.Room(id: "!room:a", name: "Secret room", unread: 3)])
    try store.save(try #require(WidgetSnapshot(accounts: [account]).encoded()))
    try registry.save(
      AccountList(accounts: [AccountRecord(userId: "@alice:a", slot: .legacy)]))
    let environment = WidgetEnvironment(
      accounts: { registry.load() }, appLockIsOn: { false }, showsPreviews: { false },
      count: { _ in nil }, reload: {})
    let widgets = Widgets(
      setting: WidgetPreviewSetting(suiteName: "widgets-283-\(UUID().uuidString)"),
      writer: WidgetSnapshotWriter(
        store: store, environment: environment, clock: ContinuousClock()),
      registry: registry, background: SystemBackgroundAssertions())
    return (widgets, store)
  }

  private func text(_ store: WidgetSnapshotStore) -> String {
    String(decoding: store.data() ?? Data(), as: UTF8.self)
  }

  @Test(arguments: [
    SessionChange.signedOut(userId: "@alice:a"), .storeCleared(failed: false),
  ])
  func theRoomsAreGoneWhenTheSessionChangeReturns(change: SessionChange) throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let (widgets, store) = try widgets(AccountRegistry(containerURL: directory))
    widgets.sessionChanged(change, in: .legacy)
    #expect(!text(store).contains("Secret room"))
  }
}
