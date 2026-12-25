import ChatListTestSupport
import Domain
import DomainTestSupport
import Testing

@testable import ChatList

@MainActor
struct ChatListShortcutsTests {
  private func room(
    _ id: String, favourite: Bool = false, lowPriority: Bool = false, space: Bool = false
  ) -> RoomSummary {
    RoomSummary(
      id: id, name: id, lastMessageText: nil, lastMessageSender: nil, lastActivity: nil,
      isFavourite: favourite, isSpace: space, isLowPriority: lowPriority)
  }

  private func loaded(_ rooms: [RoomSummary]) async -> (ChatListViewModel, Task<Void, Never>) {
    let repository = FakeRoomListRepository()
    let viewModel = ChatListViewModel(repository: repository, logOut: { true })
    let task = Task { await viewModel.start() }
    await waitUntil { repository.isStarted }
    repository.send(rooms)
    await waitUntil { viewModel.state != .loading }
    return (viewModel, task)
  }

  @Test func theOrderIsTheOneOnScreenWithoutSpaces() async {
    let (viewModel, task) = await loaded([
      room("low", lowPriority: true), room("a"), room("space", space: true),
      room("star", favourite: true),
    ])
    #expect(viewModel.shownChatIds == ["star", "a", "low"])
    viewModel.select(.favourites)
    #expect(viewModel.shownChatIds == ["star"])
    viewModel.select(.all)
    viewModel.query = "a"
    #expect(viewModel.shownChatIds == ["star", "a"])
    task.cancel()
  }

  @Test func aNumberPicksTheChipAtThatPlace() async {
    let (viewModel, task) = await loaded([room("a")])
    #expect(viewModel.listTitles == ChatListViewModel.Filter.allCases.map(\.title))
    viewModel.selectList(at: 1)
    #expect(viewModel.filter == .unread)
    viewModel.selectList(at: 8)
    #expect(viewModel.filter == .unread)
    task.cancel()
  }
}
