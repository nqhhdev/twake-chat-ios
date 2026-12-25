import ChatListTestSupport
import Domain
import DomainTestSupport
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
    await waitUntil { repository.isStarted }
    let before = viewModel.sectionBuilds
    let alpha = room("!a", "Alpha", unread: 1, mentions: 2)
    let beta = room("!b", "Beta")
    repository.send([alpha, beta])
    await waitUntil { viewModel.state != .loading }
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

  @Test func foldedNamesMatchLikeTextMatch() {
    let names = ["Team", "équipe", "Straße", "ALPHA", "Đội Hà Nội"]
    let queries = ["team", "ÉQUIPE", "equipe", "strasse", "alpha", "ss", "doi", "ha noi"]
    for name in names {
      let folded = ChatListSections.FoldedName(name: name)
      for query in queries {
        let matched = ChatListSections.matches(folded: folded, needle: TextMatch.fold(query))
        #expect(matched == TextMatch.contains(name, query: query), "\(name) / \(query)")
      }
    }
  }

  @Test func filteringTwoThousandRoomsReadsTheFoldedNamesAndAsksOncePerMatch() {
    let rooms = (0..<2_000).map { index in
      room("!\(index)", "Room \(index)", invite: index.isMultiple(of: 13))
    }
    let folds = (0..<2_000).map { index in
      ChatListSections.FoldedName(name: index.isMultiple(of: 10) ? "Alpha" : "Beta")
    }
    var asked: [String] = []

    let sections = ChatListSections.partition(rooms: rooms, foldedNames: folds, query: "Alpha") {
      asked.append($0.id)
      return true
    }

    let matched = stride(from: 0, to: 2_000, by: 10)
    #expect(asked == matched.filter { !$0.isMultiple(of: 13) }.map { "!\($0)" })
    #expect(sections.visibleRooms.map(\.id) == matched.map { "!\($0)" })
  }

  @Test func filteringTwoThousandRoomsDoesNotGrowQuadratically() {
    let rooms = (0..<2_000).map { room("!\($0)", "Room \($0)") }
    let folds = rooms.map { ChatListSections.FoldedName(name: $0.name) }
    let clock = ContinuousClock()
    let fastest = (0..<5).map { _ in
      clock.measure {
        _ = ChatListSections.partition(rooms: rooms, foldedNames: folds, query: "Room") { _ in
          true
        }
      }
    }.min()
    #expect(fastest.map { $0 < .milliseconds(200) } == true)
  }
}
