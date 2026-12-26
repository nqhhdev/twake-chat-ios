import ChatListTestSupport
import Domain
import DomainTestSupport
import Testing

@testable import ChatList

@MainActor
struct LeaveChatsTests {
  private let team = RoomSummary(
    id: "!team:example.org", name: "Team", lastMessageText: nil, lastMessageSender: nil,
    lastActivity: nil)
  private let notes = RoomSummary(
    id: "!notes:example.org", name: "Notes", lastMessageText: nil, lastMessageSender: nil,
    lastActivity: nil)

  @Test func aSwipeOrMenuLeaveAsksWithTheFactsFirst() async throws {
    let repository = FakeRoomListRepository()
    repository.standings = [team.id: LeaveStanding(isLastOwner: true)]
    repository.unsent = [team.id: LeaveUnsent(messages: 1)]
    let viewModel = ChatListViewModel(repository: repository, logOut: { true })

    await viewModel.askToLeave([team])

    let request = try #require(viewModel.leaveRequest)
    #expect(repository.decisions.isEmpty)
    #expect(request.title == "Leave Team?")
    #expect(request.warning.canChooseOwner)
    #expect(request.warning.lines.count == 3)

    await viewModel.confirmLeave(request)

    #expect(repository.decisions == ["leave \(team.id)"])
    #expect(viewModel.leaveRequest == nil)
    #expect(viewModel.leftRoomIds == [team.id])
  }

  @Test func severalChatsGetOneRequest() async throws {
    let repository = FakeRoomListRepository()
    repository.standings = [
      team.id: LeaveStanding(isLastOwner: true), notes.id: LeaveStanding(isAlone: true),
    ]
    let viewModel = ChatListViewModel(repository: repository, logOut: { true })

    await viewModel.askToLeave([team, notes])

    let request = try #require(viewModel.leaveRequest)
    #expect(Set(repository.checkedRooms) == [team.id, notes.id])
    #expect(request.warning.lines.contains("You are the only owner of Team."))
    #expect(request.warning.lines.contains("You are the only one in Notes."))

    await viewModel.confirmLeave(request)

    #expect(repository.decisions == ["leave \(team.id)", "leave \(notes.id)"])
  }

  @Test func aSpaceRowIsCheckedTheSameWay() async {
    let repository = FakeRoomListRepository()
    let space = RoomSummary(
      id: "!space:example.org", name: "Space", lastMessageText: nil, lastMessageSender: nil,
      lastActivity: nil, isSpace: true)
    let viewModel = ChatListViewModel(repository: repository, logOut: { true })

    await viewModel.askToLeave([space])

    #expect(repository.checkedRooms == [space.id])
    #expect(repository.decisions.isEmpty)
  }

  @Test func noDialogOpensOnceThePersonHasMovedOn() async {
    let repository = FakeRoomListRepository()
    let (release, released) = AsyncStream<Void>.makeStream()
    repository.standingGate = {
      for await _ in release { break }
    }
    let viewModel = ChatListViewModel(repository: repository, logOut: { true })
    let asking = Task { await viewModel.askToLeave([team]) }
    while repository.checkedRooms.isEmpty { await Task.yield() }
    #expect(viewModel.isCheckingLeave)

    viewModel.cancelLeaveCheck()
    released.yield()
    await asking.value

    #expect(viewModel.leaveRequest == nil)
    #expect(!viewModel.isCheckingLeave)
  }

  @Test func aLeftChatIsReportedGone() async {
    var gone: [String] = []
    let viewModel = ChatListViewModel(
      repository: FakeRoomListRepository(), onRoomGone: { gone.append($0) }, logOut: { true })

    await viewModel.leave(team)

    #expect(gone == [team.id])
  }

  @Test func aChatTheServerRemovedIsReportedGoneOnceTheListDropsIt() async {
    let repository = FakeRoomListRepository()
    var gone: [String] = []
    let viewModel = ChatListViewModel(
      repository: repository, onRoomGone: { gone.append($0) }, logOut: { true })
    let task = Task { await viewModel.start() }
    defer { task.cancel() }
    await waitUntil { repository.isStarted }
    repository.send([team, notes])
    await waitUntil { viewModel.loadedRooms.count == 2 }

    repository.stays = [team.id: .gone, notes.id: .joined]
    repository.send([])

    await waitUntil { !gone.isEmpty }
    #expect(gone == [team.id])
  }
}
