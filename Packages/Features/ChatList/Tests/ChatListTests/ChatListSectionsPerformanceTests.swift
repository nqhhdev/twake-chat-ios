import Domain
import XCTest

@testable import ChatList

@MainActor
final class ChatListSectionsPerformanceTests: XCTestCase {
  private let rooms = (0..<2000).map { index in
    RoomSummary(
      id: "!\(index):example.org", name: "Équipe \(index)", lastMessageText: "Hello",
      lastMessageSender: "Bob", lastActivity: nil, unreadCount: index % 7 == 0 ? 3 : 0,
      mentionCount: index % 31 == 0 ? 1 : 0, isInvite: index % 101 == 0,
      isFavourite: index % 13 == 0, isSpace: index % 97 == 0, isLowPriority: index % 17 == 0)
  }

  func testSectionsOfTwoThousandChats() {
    var shown = 0
    measure(metrics: [XCTClockMetric(), XCTMemoryMetric()]) {
      let index = ChatListSections.RoomIndex.make(state: .loaded(rooms))
      shown =
        ChatListSections.partition(
          rooms: index.rooms, foldedNames: index.foldedNames, query: ""
        ) { _ in true }.visibleRooms.count
    }
    XCTAssertEqual(shown, rooms.count)
  }

  func testFilteringTwoThousandChatsByName() {
    let index = ChatListSections.RoomIndex.make(state: .loaded(rooms))
    var shown = 0
    measure(metrics: [XCTClockMetric()]) {
      for query in ["e", "eq", "equipe 1", "equipe 19", "nobody"] {
        shown +=
          ChatListSections.partition(
            rooms: index.rooms, foldedNames: index.foldedNames, query: query
          ) { _ in true }.visibleRooms.count
      }
    }
    XCTAssertGreaterThan(shown, 0)
  }
}
