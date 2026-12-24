import ChatListTestSupport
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
  ) async -> ChatListViewModel {
    let viewModel = ChatListViewModel(
      repository: repository, reports: reports,
      block: { id in
        await MainActor.run { blocked.ids.append(id) }
        return true
      },
      logOut: { true })
    await viewModel.refreshReportSupport()
    await viewModel.openReport(of: invite)
    return viewModel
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
    let viewModel = await opened(reports, repository: repository, blocked: blocked)
    #expect(viewModel.inviteReport?.choices.first?.isOn == false)
    await viewModel.inviteReport?.submit()
    #expect(reports.reports == ["room !i:example.org "])
    #expect(repository.decisions == ["decline !i:example.org"])
    #expect(blocked.ids.isEmpty)
  }

  @Test func blocksTheInviterWhenAsked() async {
    let repository = FakeRoomListRepository()
    let blocked = Blocked()
    let viewModel = await opened(spammer(), repository: repository, blocked: blocked)
    viewModel.inviteReport?.choices[0].isOn = true
    await viewModel.inviteReport?.submit()
    #expect(repository.decisions == ["decline !i:example.org"])
    #expect(blocked.ids == ["@spam:example.org"])
  }

  @Test func aFailedReportKeepsTheInvitation() async {
    let reports = spammer()
    reports.error = .requestFailed
    let repository = FakeRoomListRepository()
    let blocked = Blocked()
    let viewModel = await opened(reports, repository: repository, blocked: blocked)
    viewModel.inviteReport?.choices[0].isOn = true
    await viewModel.inviteReport?.submit()
    #expect(viewModel.inviteReport?.errorMessage != nil)
    #expect(repository.decisions.isEmpty)
    #expect(blocked.ids.isEmpty)
  }

  @Test(arguments: [ReportSupport.unsupported, .unknown])
  func offersNoReportWithoutADefiniteYes(support: ReportSupport) async {
    let reports = spammer()
    reports.roomSupport = support
    let viewModel = await opened(reports, repository: FakeRoomListRepository(), blocked: Blocked())
    #expect(viewModel.inviteReport?.title == nil)
  }

  @Test func reopeningAfterAFailedDeclineSendsNoSecondReport() async {
    let reports = spammer()
    let repository = FakeRoomListRepository()
    repository.declineFails = true
    let viewModel = await opened(reports, repository: repository, blocked: Blocked())
    await viewModel.inviteReport?.submit()
    viewModel.inviteReport = nil
    await viewModel.openReport(of: invite)
    #expect(viewModel.inviteReport?.isSent == true)
    repository.declineFails = false
    await viewModel.inviteReport?.submit()
    #expect(reports.reports.count == 1)
    #expect(viewModel.inviteReport?.isDone == true)
  }

  @Test func anotherInvitationAndAnotherAccountStartAFreshReport() async {
    let reports = spammer()
    let repository = FakeRoomListRepository()
    repository.declineFails = true
    let viewModel = await opened(reports, repository: repository, blocked: Blocked())
    await viewModel.inviteReport?.submit()
    viewModel.inviteReport = nil
    let other = RoomSummary(
      id: "!o:example.org", name: "Other", lastMessageText: nil, lastMessageSender: nil,
      lastActivity: nil, isInvite: true)
    await viewModel.openReport(of: other)
    #expect(viewModel.inviteReport?.isSent == false)
    viewModel.inviteReport = nil
    reports.account = "@other:example.org"
    await viewModel.openReport(of: invite)
    #expect(viewModel.inviteReport?.isSent == false)
  }

  private func failedDecline(
    _ reports: FakeReportRepository, repository: FakeRoomListRepository
  ) async -> ChatListViewModel {
    repository.declineFails = true
    let viewModel = await opened(reports, repository: repository, blocked: Blocked())
    await viewModel.inviteReport?.submit()
    viewModel.inviteReport = nil
    repository.declineFails = false
    return viewModel
  }

  private func reopenedIsSent(_ viewModel: ChatListViewModel) async -> Bool? {
    await viewModel.openReport(of: invite)
    return viewModel.inviteReport?.isSent
  }

  @Test(arguments: [true, false])
  func answeringTheInvitationDropsTheKeptDecline(accept: Bool) async {
    let viewModel = await failedDecline(spammer(), repository: FakeRoomListRepository())
    await viewModel.answerInvite(invite, accept: accept)
    #expect(await reopenedIsSent(viewModel) == false)
  }

  @Test(arguments: [RoomStay.gone, .joined])
  func anInvitationAnsweredOrWithdrawnElsewhereDropsTheKeptDecline(stay: RoomStay) async {
    let reports = spammer()
    let repository = FakeRoomListRepository()
    let viewModel = await failedDecline(reports, repository: repository)
    let following = Task { await viewModel.start() }
    await waitUntil { repository.isStarted }
    repository.stays = [invite.id: stay]
    repository.send([])
    await waitUntil { await reports.keptTargets().isEmpty }
    repository.finish()
    await following.value
    #expect(await reopenedIsSent(viewModel) == false)
  }

  @Test func aListThatCannotTellKeepsTheKeptDecline() async {
    let repository = FakeRoomListRepository()
    let viewModel = await failedDecline(spammer(), repository: repository)
    await viewModel.dropGoneReports()
    #expect(await reopenedIsSent(viewModel) == true)
  }
}
