import ChatListTestSupport
import Domain
import Foundation
import Testing

@testable import ChatList

@MainActor
struct ActivityFollowedThreadsTests {
  private func thread(_ id: String, sender: String?, text: String?) -> FollowedThread {
    FollowedThread(
      entry: ThreadPrefEntry(roomId: "!team:example.org", threadId: id, pref: .follow),
      roomName: "Team", rootSenderName: sender, rootText: text, date: nil)
  }

  @Test func loadsTheFollowedThreadsInTheRepositoryOrder() async {
    let followed = [
      thread("$2", sender: "Alice", text: "Lunch?"), thread("$1", sender: nil, text: nil),
    ]
    let harness = ActivityHarness()
    harness.threads.followed = followed
    await harness.start([])
    #expect(harness.viewModel.followedThreads.isEmpty)

    await harness.viewModel.refreshActivity()

    #expect(harness.viewModel.followedThreads == followed)
    harness.stop()
  }

  @Test func withoutThreadPrefsThereIsNothingToLoad() async {
    let viewModel = ChatListViewModel(repository: FakeRoomListRepository(), logOut: { true })
    await viewModel.refreshActivity()
    #expect(viewModel.followedThreads.isEmpty)
  }

  @Test func thePreviewIsTheSenderAndTheRootOrAPlaceholder() {
    #expect(
      ChatListViewModel.preview(of: thread("$1", sender: "Alice", text: "Lunch?"))
        == "Alice: Lunch?")
    #expect(ChatListViewModel.preview(of: thread("$1", sender: nil, text: "Lunch?")) == "Lunch?")
    #expect(ChatListViewModel.preview(of: thread("$1", sender: "Alice", text: nil)) == "Thread")
    #expect(ChatListViewModel.preview(of: thread("$1", sender: "Alice", text: "")) == "Thread")
  }

  @Test func threadsWithNewRepliesComeBeforeTheOnlyFollowedOnes() async {
    let followed = [thread("$1", sender: "Alice", text: "Lunch?")]
    let active = FollowedThread(
      entry: ThreadPrefEntry(roomId: "!team:example.org", threadId: "$2", pref: .follow),
      roomName: "Team", rootSenderName: "Me", rootText: "Plan", date: Date(),
      latestSenderName: "Bob", latestText: "Done", replyCount: 3)
    let harness = ActivityHarness()
    harness.threads.followed = followed
    harness.threads.active = ["!team:example.org": [active]]
    await harness.start([ActivityHarness.room("!team:example.org")])
    await harness.viewModel.refreshActivity()
    #expect(harness.viewModel.followedThreads.map(\.entry.threadId) == ["$2", "$1"])
    harness.stop()
  }

  @Test func aThreadWithRepliesPreviewsItsLatestReply() {
    let entry = ThreadPrefEntry(roomId: "!team:example.org", threadId: "$2", pref: .follow)
    let many = FollowedThread(
      entry: entry, roomName: "Team", rootSenderName: "Me", rootText: "Plan", date: nil,
      latestSenderName: "Bob", latestText: "Done", replyCount: 3)
    let one = FollowedThread(
      entry: entry, roomName: "Team", rootSenderName: "Me", rootText: "Plan", date: nil,
      latestSenderName: "Bob", latestText: "Done", replyCount: 1)
    #expect(ChatListViewModel.preview(of: many) == "3 replies · Bob: Done")
    #expect(ChatListViewModel.preview(of: one) == "Bob: Done")
  }
}
