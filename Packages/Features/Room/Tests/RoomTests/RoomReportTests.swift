import DesignSystem
import Domain
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct RoomReportTests {
  private let bob = RoomMember(id: "@bob:example.org", displayName: "Bob", membership: .joined)
  private let me = RoomMember(
    id: "@me:example.org", displayName: "Me", membership: .joined, isOwn: true)

  private func loaded(
    _ reports: FakeReportRepository, repository: FakeRoomDetailsRepository = .init(),
    onLeft: @escaping @MainActor () -> Void = {}
  ) async -> RoomDetailsViewModel {
    repository.detailsResult = .success(
      RoomDetails(
        id: "!r:example.org", name: "Team", topic: nil, alias: nil, isDirect: false,
        isEncrypted: true, isPublic: false, joinedMemberCount: 2))
    repository.members = [bob, me]
    repository.reports = reports
    let viewModel = RoomDetailsViewModel(
      roomId: "!r:example.org", repository: repository, onLeft: onLeft)
    await viewModel.load()
    return viewModel
  }

  @Test func offersTheRoomReportOnlyWhenSupported() async {
    let reports = FakeReportRepository()
    #expect(await loaded(reports).canReportRoom)
    reports.roomSupport = .unsupported
    #expect(await !loaded(reports).canReportRoom)
    reports.roomSupport = .unknown
    #expect(await !loaded(reports).canReportRoom)
  }

  @Test func offersThePersonReportUntilTheServerRefusesIt() async {
    let reports = FakeReportRepository()
    let viewModel = await loaded(reports)
    #expect(viewModel.canReport(bob))
    #expect(!viewModel.canReport(me))
    reports.error = .unsupported
    let flow = viewModel.personReport(bob)
    await flow?.submit()
    #expect(flow?.isUnsupported == true)
    #expect(!viewModel.canReport(bob))
  }

  @Test func anUnknownPersonDoesNotHideTheReport() async {
    let reports = FakeReportRepository()
    reports.error = .requestFailed
    let viewModel = await loaded(reports)
    await viewModel.personReport(bob)?.submit()
    #expect(viewModel.canReport(bob))
  }

  @Test func reportsThePersonWithTheReason() async {
    let reports = FakeReportRepository()
    let flow = await loaded(reports).personReport(bob)
    flow?.reason = "spam"
    await flow?.submit()
    #expect(reports.reports == ["person @bob:example.org spam"])
    #expect(flow?.isDone == true)
  }

  @Test func reportsThenLeaves() async {
    let reports = FakeReportRepository()
    let repository = FakeRoomDetailsRepository()
    var left = 0
    let viewModel = await loaded(reports, repository: repository) { left += 1 }
    let flow = viewModel.roomReport()
    #expect(flow?.choices.first?.isOn == true)
    await flow?.submit()
    #expect(reports.reports == ["room !r:example.org "])
    #expect(repository.leftRooms == ["!r:example.org"])
    #expect(left == 1)
    #expect(!viewModel.isLeaving)
  }

  @Test func aFailedReportDoesNotLeave() async {
    let reports = FakeReportRepository()
    reports.error = .requestFailed
    let repository = FakeRoomDetailsRepository()
    let viewModel = await loaded(reports, repository: repository)
    let flow = viewModel.roomReport()
    await flow?.submit()
    #expect(repository.leftRooms.isEmpty)
    #expect(flow?.errorMessage != nil)
    #expect(viewModel.errorMessage == nil)
  }

  @Test func aFailedLeaveIsRetriedWithoutASecondReport() async {
    let reports = FakeReportRepository()
    let repository = FakeRoomDetailsRepository()
    repository.leaveResult = .failure(.requestFailed)
    let viewModel = await loaded(reports, repository: repository)
    let flow = viewModel.roomReport()
    await flow?.submit()
    #expect(flow?.isSent == true)
    #expect(flow?.isDone == false)
    repository.leaveResult = .success(())
    await flow?.submit()
    #expect(flow?.isDone == true)
    #expect(reports.reports.count == 1)
    #expect(viewModel.errorMessage == nil)
  }
}
