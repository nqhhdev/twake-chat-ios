import AppShared
import Domain
import Foundation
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
      slot: .legacy, userId: "@alice:b", rooms: rooms, avatar: { _ in nil })
    #expect(account.rooms.map(\.id) == ["!b", "!d", "!e"])
    #expect(account.favourites.map(\.id) == ["!f"])
    #expect(account.unreadTotal == 5)
    #expect(account.rooms.first?.preview == "hello")
  }
}
