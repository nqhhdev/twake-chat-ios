import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import SwiftUI
import Testing

@testable import Room

@MainActor
struct TimelinePagingTests {
  private let start = TimelineItem(id: "start", kind: .timelineStart)

  private func item(_ id: String) -> TimelineItem {
    TimelineItem(
      id: id,
      kind: .message(
        TimelineMessage(
          eventId: id, senderId: "@bob:example.org", senderName: "Bob", isOwn: false,
          date: Date(timeIntervalSince1970: 1_700_000_000), body: .text("hello"))))
  }

  private func open(
    _ repository: FakeTimelineRepository, showing list: [TimelineItem]
  ) async -> (RoomViewModel, Task<Void, Never>) {
    let viewModel = RoomViewModel(
      roomId: "!room:example.org", roomName: "Team", repository: repository,
      media: FakeMediaRepository())
    viewModel.rowsClock = ImmediateRowsClock()
    viewModel.waitForMarkRead = { _ in }
    viewModel.historyLoading = HistoryLoading(pause: .zero, maxEmptyPagesAtTop: 3)
    let task = Task { await viewModel.start() }
    await waitUntil { repository.calls.contains(.open) }
    repository.publish(list)
    await waitUntil { viewModel.state == .loaded(list) }
    return (viewModel, task)
  }

  private func close(_ repository: FakeTimelineRepository, _ task: Task<Void, Never>) async {
    repository.finish()
    await task.value
  }

  private func pages(_ repository: FakeTimelineRepository) -> Int {
    repository.calls.filter { $0 == .loadOlder }.count
  }

  @Test func aReaderAtTheTopGetsPageAfterPageUntilTheStart() async {
    let repository = FakeTimelineRepository()
    let (viewModel, task) = await open(repository, showing: [item("$9")])
    viewModel.rowsClock = ContinuousClock()
    viewModel.historyLoading = HistoryLoading(pause: .milliseconds(50))
    let older = (1...6).map { item("$\($0)") }
    let marker = start
    let last = item("$9")
    repository.beforeOlderAnswers = { [weak repository] in
      guard let repository else { return }
      let page = repository.calls.filter { $0 == .loadOlder }.count
      let shown = Array(older.suffix(min(page, older.count))) + [last]
      repository.publish(page < older.count ? shown : [marker] + shown)
    }

    await viewModel.loadOlderAtTop()

    #expect(viewModel.reachedStart)
    #expect(pages(repository) == older.count)
    await close(repository, task)
  }

  @Test func pagesThatShowNothingStopAndTheNextPullGoesOn() async {
    let repository = FakeTimelineRepository()
    let (viewModel, task) = await open(repository, showing: [item("$9")])

    await viewModel.loadOlderAtTop()
    #expect(pages(repository) == 3)
    await viewModel.loadOlderAtTop()
    #expect(pages(repository) == 6)
    await close(repository, task)
  }

  @Test func aFailedPageWaitsForTheNextPull() async {
    let repository = FakeTimelineRepository()
    let (viewModel, task) = await open(repository, showing: [item("$9")])
    repository.failsOlder = true

    await viewModel.loadOlderAtTop()
    #expect(pages(repository) == 1)
    await viewModel.loadOlderAtTop()
    #expect(pages(repository) == 2)
    await close(repository, task)
  }

  @Test func onePageIsAskedAtATimeAndLeavingTheTopStopsThePaging() async {
    let repository = FakeTimelineRepository()
    let (viewModel, task) = await open(repository, showing: [item("$9")])
    let (held, release) = AsyncStream<Void>.makeStream()
    repository.beforeOlderAnswers = { for await _ in held {} }

    let first = Task { await viewModel.loadOlderAtTop() }
    await waitUntil { pages(repository) == 1 }
    let second = Task { await viewModel.loadOlderAtTop() }
    for _ in 0..<20 { await Task.yield() }
    #expect(pages(repository) == 1)

    first.cancel()
    second.cancel()
    release.finish()
    await first.value
    await second.value
    #expect(pages(repository) == 1)
    await close(repository, task)
  }

  @Test func aReaderAtTheBottomOfAPlaceGetsNewerPagesWhileTheyShowMore() async {
    let repository = FakeTimelineRepository()
    let focused = FakeFocusedTimeline([item("$1")])
    repository.script(focused, on: "$1")
    let (viewModel, task) = await open(repository, showing: [item("$9")])
    viewModel.rowsClock = ContinuousClock()
    await viewModel.jump(toEvent: "$1")
    viewModel.rowsClock = ImmediateRowsClock()
    focused.newerResults = [
      [item("$1"), item("$2")], [item("$1"), item("$2"), item("$3")],
    ]

    await viewModel.loadNewerAtBottom()

    await waitUntil { viewModel.state == .loaded([item("$1"), item("$2"), item("$3")]) }
    #expect(focused.newerPages >= 2)
    await close(repository, task)
  }

  private func frame(_ minY: CGFloat, height: CGFloat = 40) -> CGRect {
    CGRect(x: 0, y: minY, width: 390, height: height)
  }

  private let viewport = CGRect(x: 0, y: 1000, width: 390, height: 600)

  @Test(arguments: [0, -20, 60] as [CGFloat])
  func theRowAfterTheTopOneKeepsItsOffset(topOffset: CGFloat) async throws {
    let repository = FakeTimelineRepository()
    let (viewModel, task) = await open(repository, showing: [item("$9"), item("$10")])
    let frames = ["$9": frame(1000 + topOffset), "$10": frame(1040 + topOffset)]

    let anchor = try #require(viewModel.paginationAnchor(frames: frames, viewport: viewport))

    #expect(anchor.rowId == "$10")
    #expect(abs(anchor.point.y * (600 - 40) - (topOffset + 40)) < 0.001)
    await close(repository, task)
  }

  @Test func theTopRowKeepsItsOffsetWhenNoRowFollowsOnTheScreen() async throws {
    let repository = FakeTimelineRepository()
    let day = TimelineItem(id: "day", kind: .dayDivider(Date(timeIntervalSince1970: 1_700_000_000)))
    let (viewModel, task) = await open(repository, showing: [day, item("$9"), item("$10")])
    let frames = [
      "day": frame(900, height: 30), "$9": frame(950, height: 800),
      "$10": frame(1750),
    ]

    let anchor = try #require(viewModel.paginationAnchor(frames: frames, viewport: viewport))

    #expect(anchor.rowId == "$9")
    #expect(abs(anchor.point.y * (600 - 800) - -50) < 0.001)
    #expect(
      viewModel.paginationAnchor(frames: [:], viewport: viewport)
        == PaginationAnchor(rowId: "$9", point: RoomMetrics.topAnchor))
    await close(repository, task)
  }

  @Test(arguments: [false, true])
  func aJumpWaitsForTheRunningPageInsteadOfCountingIt(toDay: Bool) async {
    let repository = FakeTimelineRepository()
    let (viewModel, task) = await open(repository, showing: [item("$9")])
    let (held, release) = AsyncStream<Void>.makeStream()
    repository.beforeOlderAnswers = { for await _ in held {} }
    repository.refuse(focusOn: "$missing")
    let running = Task { await viewModel.loadOlder() }
    await waitUntil { pages(repository) == 1 }

    let jump = Task {
      if toDay {
        await viewModel.jump(toDate: .distantPast, maxPages: 1)
      } else {
        await viewModel.jump(toEvent: "$missing", maxPages: 1)
      }
    }
    for _ in 0..<50 { await Task.yield() }
    #expect(viewModel.toast == nil)
    release.finish()
    _ = await running.value
    await jump.value

    #expect(pages(repository) == 2)
    await close(repository, task)
  }
}
