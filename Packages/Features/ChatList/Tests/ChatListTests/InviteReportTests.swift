import ChatListTestSupport
import DesignSystem
import Domain
import DomainTestSupport
import Testing

@testable import ChatList

@MainActor
struct InviteReportTests {
  private let invite = RoomSummary(
    id: "!i:example.org", name: "Prize", lastMessageText: nil, lastMessageSender: nil,
    lastActivity: nil, isInvite: true)

  @MainActor
  private final class Blocked {
    var ids: [String] = []
  }

  private func opened(
    _ reports: FakeReportRepository, repository: FakeRoomListRepository, blocked: Blocked
  ) async -> ReportFlow? {
    let viewModel = ChatListViewModel(
      repository: repository, reports: reports,
      block: { id in
        await MainActor.run { blocked.ids.append(id) }
        return true
      },
      logOut: { true })
    await viewModel.refreshReportSupport()
    await viewModel.openReport(of: invite)
    return viewModel.inviteReport
  }

  private func spammer() -> FakeReportRepository {
    let reports = FakeReportRepository()
    reports.invitedBy = ReportedPerson(id: "@spam:example.org", name: "Spam")
    return reports
  }

  @Test func reportsThenDeclinesAndDoesNotBlockByDefault() async {
    let reports = spammer()
    let repository = FakeRoomListRepository()
    let blocked = Blocked()
    let flow = await opened(reports, repository: repository, blocked: blocked)
    #expect(flow?.choices.first?.isOn == false)
    await flow?.submit()
    #expect(reports.reports == ["room !i:example.org "])
    #expect(repository.decisions == ["decline !i:example.org"])
    #expect(blocked.ids.isEmpty)
  }

  @Test func blocksTheInviterWhenAsked() async {
    let repository = FakeRoomListRepository()
    let blocked = Blocked()
    let flow = await opened(spammer(), repository: repository, blocked: blocked)
    flow?.choices[0].isOn = true
    await flow?.submit()
    #expect(repository.decisions == ["decline !i:example.org"])
    #expect(blocked.ids == ["@spam:example.org"])
  }

  @Test func aFailedReportKeepsTheInvitation() async {
    let reports = spammer()
    reports.error = .requestFailed
    let repository = FakeRoomListRepository()
    let blocked = Blocked()
    let flow = await opened(reports, repository: repository, blocked: blocked)
    flow?.choices[0].isOn = true
    await flow?.submit()
    #expect(repository.decisions.isEmpty)
    #expect(blocked.ids.isEmpty)
  }

  @Test(arguments: [ReportSupport.unsupported, .unknown])
  func offersNoReportWithoutADefiniteYes(support: ReportSupport) async {
    let reports = spammer()
    reports.roomSupport = support
    let flow = await opened(reports, repository: FakeRoomListRepository(), blocked: Blocked())
    #expect(flow == nil)
  }
}
