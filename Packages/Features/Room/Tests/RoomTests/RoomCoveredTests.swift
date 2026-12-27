import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct RoomCoveredTests {
  private let date = Date(timeIntervalSince1970: 1_700_000_000)
  private let screen = UUID()

  private func message(_ id: String) -> TimelineItem {
    TimelineItem(
      id: id,
      kind: .message(
        TimelineMessage(
          eventId: id, senderId: "@bob:example.org", senderName: "Bob", isOwn: false, date: date,
          body: .text("hello"))))
  }

  private func viewModel(
    _ repository: FakeTimelineRepository, thread: FakeTimelineRepository? = nil
  ) -> RoomViewModel {
    let viewModel = RoomViewModel(
      roomId: "!room:example.org", roomName: "Team", repository: repository,
      media: FakeMediaRepository(),
      threadTimeline: thread.map { thread -> ThreadTimeline in { _ in thread } })
    viewModel.waitForMarkRead = { _ in }
    viewModel.unreadHoldLimit = .seconds(600)
    viewModel.isVoiceOverRunning = { false }
    return viewModel
  }

  private func count(
    _ call: FakeTimelineRepository.Call, _ repository: FakeTimelineRepository
  ) -> Int {
    repository.calls.filter { $0 == call }.count
  }

  private func publish(
    _ repository: FakeTimelineRepository, _ ids: [String], on viewModel: RoomViewModel
  ) async {
    let items = ids.map(message)
    repository.publish(items)
    await waitUntil { viewModel.state == .loaded(items) }
  }

  private func shown(
    _ viewModel: RoomViewModel, _ repository: FakeTimelineRepository, _ ids: [String]
  ) async {
    viewModel.screenAppeared(screen)
    await waitUntil { repository.calls.contains(.open) }
    await publish(repository, ids, on: viewModel)
  }

  private func cover(_ viewModel: RoomViewModel, _ repository: FakeTimelineRepository) async {
    let saved = repository.savedDrafts.count
    viewModel.screenDisappeared(screen)
    await waitUntil { repository.savedDrafts.count > saved }
  }

  @Test func aCoveredChatKeepsItsTimelineRowsAndPlace() async {
    let repository = FakeTimelineRepository()
    let viewModel = viewModel(repository)
    await shown(viewModel, repository, ["$1", "$2", "$3"])
    viewModel.moveList(.dragged)
    let rows = viewModel.rows.map(\.id)
    let timeline = viewModel.timelineTask

    await cover(viewModel, repository)
    viewModel.screenAppeared(screen)

    #expect(timeline != nil)
    #expect(viewModel.timelineTask == timeline)
    #expect(viewModel.rows.map(\.id) == rows)
    #expect(viewModel.listPosition == .reader)
    await publish(repository, ["$1", "$2", "$3", "$4"], on: viewModel)
    #expect(count(.open, repository) == 1)
    #expect(count(.close, repository) == 0)
    viewModel.leaveChat()
  }

  @Test func leavingTheChatClosesTheTimelineAndComingBackOpensItAgain() async {
    let repository = FakeTimelineRepository()
    let viewModel = viewModel(repository)
    await shown(viewModel, repository, ["$1"])

    viewModel.leaveChat()
    viewModel.screenDisappeared(screen)
    await waitUntil { repository.calls.contains(.close) }

    viewModel.screenAppeared(screen)
    await waitUntil { count(.open, repository) == 2 }
    viewModel.leaveChat()
  }

  @Test func leavingACoveredChatClosesItWithoutAReceipt() async {
    let repository = FakeTimelineRepository()
    let viewModel = viewModel(repository)
    await shown(viewModel, repository, ["$1"])
    await cover(viewModel, repository)
    await publish(repository, ["$1", "$2"], on: viewModel)
    let marks = count(.markAsRead, repository)

    viewModel.leaveChat()
    await waitUntil { repository.calls.contains(.close) }

    #expect(count(.markAsRead, repository) == marks)
  }

  @Test func aCoveredChatSendsNoReceiptUntilItIsSeenAgain() async {
    let repository = FakeTimelineRepository()
    let viewModel = viewModel(repository)
    await shown(viewModel, repository, ["$1"])
    await cover(viewModel, repository)
    let marks = count(.markAsRead, repository)

    await publish(repository, ["$1", "$2"], on: viewModel)
    for _ in 0..<20 { await Task.yield() }
    #expect(count(.markAsRead, repository) == marks)

    viewModel.screenAppeared(screen)
    await waitUntil { count(.markAsRead, repository) > marks }
    viewModel.leaveChat()
  }

  @Test func theUnreadDividerIsStillThereOnReturn() async {
    let repository = FakeTimelineRepository()
    repository.position = ReadPosition(
      eventId: "$1", readAt: date.addingTimeInterval(1), isOffline: false, isAllRead: false)
    let viewModel = viewModel(repository)
    await shown(viewModel, repository, ["$1", "$2", "$3"])
    #expect(viewModel.rows.map(\.id).contains(RoomViewModel.unreadDividerId))
    let rows = viewModel.rows.map(\.id)
    let timeline = viewModel.timelineTask

    await cover(viewModel, repository)
    viewModel.screenAppeared(screen)

    #expect(timeline != nil)
    #expect(viewModel.timelineTask == timeline)
    #expect(viewModel.rows.map(\.id) == rows)
    viewModel.leaveChat()
  }

  @Test func whatDecoratesTheRoomIsReadAgainOnReturn() async {
    let repository = FakeTimelineRepository()
    let viewModel = viewModel(repository)
    repository.schedulingOn = true
    await shown(viewModel, repository, ["$1"])
    await waitUntil { viewModel.canSchedule }
    await cover(viewModel, repository)
    repository.schedulingOn = false

    viewModel.screenAppeared(screen)

    await waitUntil { !viewModel.canSchedule }
    viewModel.leaveChat()
  }

  @Test func aMemoryWarningFreesOnlyACoveredTimeline() async {
    let repository = FakeTimelineRepository()
    let viewModel = viewModel(repository)
    await shown(viewModel, repository, ["$1"])

    viewModel.releaseCoveredTimeline()
    #expect(viewModel.timelineTask != nil)

    await cover(viewModel, repository)
    viewModel.releaseCoveredTimeline()
    await waitUntil { repository.calls.contains(.close) }
  }

  @Test func leavingAThreadClosesItsTimeline() async throws {
    let repository = FakeTimelineRepository()
    let threadRepository = FakeTimelineRepository()
    let viewModel = viewModel(repository, thread: threadRepository)
    viewModel.openThread(root: "$1")
    let thread = try #require(viewModel.openedThread)
    thread.screenAppeared(screen)
    await waitUntil { threadRepository.calls.contains(.open) }

    viewModel.openedThread = nil

    await waitUntil { threadRepository.calls.contains(.close) }
  }
}
