import Domain
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct LeaveChatTests {
  private let repository = FakeRoomDetailsRepository()

  private func makeViewModel() -> RoomDetailsViewModel {
    RoomDetailsViewModel(roomId: "!r:example.org", repository: repository, onLeft: {})
  }

  @Test func leaveChatAsksWithTheFactsFirst() async {
    repository.standings = ["!r:example.org": LeaveStanding(isLastOwner: true)]
    let viewModel = makeViewModel()

    await viewModel.askToLeave()

    #expect(viewModel.leaveWarning?.canChooseOwner == true)
    #expect(repository.checkedRooms == ["!r:example.org"])
    #expect(repository.leftRooms.isEmpty)
  }

  @Test func reportAndLeaveShowsTheSameFactsInItsSheet() async throws {
    repository.standings = ["!r:example.org": LeaveStanding(isLastOwner: true)]
    repository.reports = FakeReportRepository()
    let viewModel = makeViewModel()
    await viewModel.loadReportSupport()

    let flow = try #require(await viewModel.roomReport())

    #expect(
      flow.shownLeaveNotes.contains(
        "You are the only owner. Once you leave, nobody else can change the roles or settings of this chat."
      ))
    flow.choices[0].isOn = false
    #expect(flow.shownLeaveNotes.isEmpty)
  }
}
