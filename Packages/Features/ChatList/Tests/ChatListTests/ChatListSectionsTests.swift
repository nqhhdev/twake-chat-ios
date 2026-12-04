import ChatListTestSupport
import Domain
import Foundation
import Testing

@testable import ChatList

@MainActor
struct ChatListSectionsTests {
  private func room(
    _ id: String, _ name: String, favourite: Bool = false, low: Bool = false, invite: Bool = false,
    unread: Int = 0, mentions: Int = 0, space: Bool = false
  ) -> RoomSummary {
    RoomSummary(
      id: id, name: name, lastMessageText: nil, lastMessageSender: nil, lastActivity: nil,
      unreadCount: unread, mentionCount: mentions, isInvite: invite, isFavourite: favourite,
      isSpace: space, isLowPriority: low)
  }

  @Test func sectionIdsKeepTheLoadedOrder() {
    let favourite = room("fav", "Fav", favourite: true)
    let other = room("other", "Other")
    let low = room("low", "Low", low: true)
    let invite = room("inv", "Inv", invite: true)
    let both = room("both", "Both", favourite: true, low: true)
    let built = ChatListSections.partition(
      rooms: [low, favourite, invite, other, both], foldedNames: [], query: ""
    ) { _ in true }
    #expect(built.invites.map(\.id) == ["inv"])
    #expect(built.favouriteRooms.map(\.id) == ["fav", "both"])
    #expect(built.otherRooms.map(\.id) == ["other"])
    #expect(built.lowPriorityRooms.map(\.id) == ["low"])
    #expect(built.joinedRooms.map(\.id) == ["low", "fav", "other", "both"])
  }

  @Test func sectionsAreBuiltOncePerInputChange() async {
    let repository = FakeRoomListRepository()
    let viewModel = ChatListViewModel(repository: repository, logOut: { true })
    let task = Task { await viewModel.start() }
    for _ in 0..<10_000 where !repository.isStarted { await Task.yield() }
    let before = viewModel.sectionBuilds
    let alpha = room("!a", "Alpha", unread: 1, mentions: 2)
    let beta = room("!b", "Beta")
    repository.send([alpha, beta])
    for _ in 0..<10_000 where viewModel.state == .loading { await Task.yield() }
    #expect(viewModel.sectionBuilds == before + 1)
    _ = viewModel.invites
    _ = viewModel.favouriteRooms
    _ = viewModel.otherRooms
    _ = viewModel.lowPriorityRooms
    _ = viewModel.joinedRooms
    _ = viewModel.visibleRooms
    _ = viewModel.hasActivity
    _ = viewModel.mentionTotal
    _ = viewModel.room(
      of: RoomSearchResult(
        eventId: "$e", senderId: "@a:b", senderName: "A", date: .now, text: "hi", roomId: "!a"))
    #expect(viewModel.sectionBuilds == before + 1)
    #expect(viewModel.otherRooms.map(\.id) == ["!a", "!b"])
    #expect(viewModel.hasActivity)
    #expect(viewModel.mentionTotal == 2)
    #expect(
      viewModel.room(
        of: RoomSearchResult(
          eventId: "$e", senderId: "@a:b", senderName: "A", date: .now, text: "hi", roomId: "!a"))?
        .name
        == "Alpha")
    viewModel.query = "alpha"
    #expect(viewModel.sectionBuilds == before + 2)
    #expect(viewModel.visibleRooms.map(\.id) == ["!a"])
    #expect(viewModel.sectionsVersion == 2)
    task.cancel()
    await task.value
  }

  @Test func foldedNamesMatchLocalizedCaseInsensitiveSearch() {
    let names = ["Team", "équipe", "Straße", "ALPHA"]
    let queries = ["team", "ÉQUIPE", "strasse", "alpha", "ss"]
    for name in names {
      let folded = ChatListSections.FoldedName(name: name)
      for query in queries {
        let needle = query.lowercased()
        let queryASCII = needle.utf8.allSatisfy { $0 < 128 }
        let matched = ChatListSections.matches(
          name: name, folded: folded, query: query, needle: needle, queryASCII: queryASCII)
        #expect(matched == name.localizedCaseInsensitiveContains(query), "\(name) / \(query)")
      }
    }
  }

  @Test func filteringTwoThousandRoomsStaysUnderTwoMilliseconds() {
    let rooms = (0..<2_000).map { index in
      room(
        "!\(index)",
        index.isMultiple(of: 10) ? "Alpha \(index)" : "Room \(index)",
        favourite: index.isMultiple(of: 7),
        low: index.isMultiple(of: 11),
        invite: index.isMultiple(of: 13))
    }
    let folds = rooms.map { ChatListSections.FoldedName(name: $0.name) }
    let clock = ContinuousClock()
    let iterations = 20
    let start = clock.now
    for _ in 0..<iterations {
      _ = ChatListSections.partition(rooms: rooms, foldedNames: folds, query: "Alpha") {
        !$0.isInvite
      }
    }
    let elapsed = start.duration(to: clock.now) / iterations
    #expect(elapsed < .milliseconds(2))
  }
}
