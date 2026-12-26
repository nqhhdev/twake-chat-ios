import ChatListTestSupport
import Testing

@testable import ChatList

@MainActor
struct TypingFollowTests {
  private let repository = FakeRoomListRepository()

  private func makeViewModel() -> ChatListViewModel {
    ChatListViewModel(repository: repository, logOut: { true })
  }

  private func settle(_ count: Int) async {
    while repository.followedTyping.count < count { await Task.yield() }
  }

  @Test(.timeLimit(.minutes(1)))
  func rowsAppearingTogetherAreReportedOnce() async {
    let viewModel = makeViewModel()

    viewModel.rowAppeared("!a")
    viewModel.rowAppeared("!b")
    viewModel.showsOpenRoom("!c")
    await settle(1)

    #expect(repository.followedTyping == [["!a", "!b", "!c"]])
  }

  @Test(.timeLimit(.minutes(1)))
  func leavingTheOpenRoomReportsTheRowsAlone() async {
    let viewModel = makeViewModel()
    viewModel.rowAppeared("!a")
    viewModel.showsOpenRoom("!c")
    await settle(1)

    viewModel.showsOpenRoom(nil)
    await settle(2)

    #expect(repository.followedTyping.last == ["!a"])
  }
}
