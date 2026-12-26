import Domain
import Testing

@testable import MatrixData

struct RoomListScopeTests {
  @Test func unreadAsksForJoinedRoomsWithUnreadMessages() {
    #expect(
      RoomListProxy.filter(.unread)
        == .all(filters: [.nonLeft, .readReceipts(expect: .messages)]))
  }

  @Test func favouritesAsksForJoinedFavourites() {
    #expect(RoomListProxy.filter(.favourites) == .all(filters: [.nonLeft, .favourite]))
  }
}
