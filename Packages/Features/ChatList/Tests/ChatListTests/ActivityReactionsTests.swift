import ChatListTestSupport
import Domain
import Foundation
import Testing

@testable import ChatList

@MainActor
struct ActivityReactionsTests {
  private let reaction = ActivityReaction(
    roomId: "!team:x", roomName: "Team", eventId: "$1", key: "👍", senderId: "@a:x",
    senderName: "Alice", reactedAt: Date(timeIntervalSince1970: 1), messageText: "Lunch?")

  @Test func loadsTheReactionsOfTheRepository() async {
    let harness = ActivityHarness()
    harness.reactions.keys = ["!team:x": ["👍"]]
    await harness.start([ActivityHarness.room("!team:x")])
    #expect(harness.viewModel.reactions.isEmpty)

    await harness.viewModel.refreshActivity()

    #expect(harness.viewModel.reactions == [FakeActivityReactions.reaction("!team:x", "👍")])
    harness.stop()
  }

  @Test func withoutARepositoryThereIsNothingToLoad() async {
    let viewModel = ChatListViewModel(repository: FakeRoomListRepository(), logOut: { true })
    await viewModel.refreshActivity()
    #expect(viewModel.reactions.isEmpty)
  }

  @Test func theTitleSaysWhoReactedWithWhat() {
    #expect(ChatListViewModel.title(of: reaction) == "Alice reacted 👍 to your message")
  }
}
