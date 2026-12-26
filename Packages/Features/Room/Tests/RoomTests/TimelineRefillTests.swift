import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import SwiftUI
import Testing
import UIKit
import os

@testable import Room

@MainActor
struct TimelineRefillTests {
  private let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 800))
  private let start = TimelineItem(id: "start", kind: .timelineStart)
  private let message = TimelineItem(
    id: "1",
    kind: .message(
      TimelineMessage(
        eventId: "$1", senderId: "@bob:example.org", senderName: "Bob", isOwn: false,
        date: Date(timeIntervalSince1970: 1_700_000_000), body: .redacted)))

  private func show(
    _ viewModel: RoomViewModel, inNavigation: Bool = false,
    visibleRows: VisibleRows = VisibleRows()
  ) {
    let screen = UIHostingController(
      rootView: TimelineScroll(
        viewModel: viewModel, bubbleWidth: 300, columnWidth: 361, visibleRows: visibleRows))
    window.rootViewController =
      inNavigation ? UINavigationController(rootViewController: screen) : screen
    window.isHidden = false
    window.layoutIfNeeded()
  }

  private func open(
    _ items: [TimelineItem], holding: (@Sendable () async -> Void)? = nil
  ) async -> (RoomViewModel, FakeTimelineRepository, Task<Void, Never>) {
    let repository = FakeTimelineRepository()
    repository.beforeOlderAnswers = holding
    let viewModel = RoomViewModel(
      roomId: "!room:example.org", roomName: "Team", repository: repository,
      media: FakeMediaRepository())
    viewModel.historyLoading = HistoryLoading(maxAutomaticPages: 3, pause: .zero)
    let task = Task { await viewModel.start() }
    await waitUntil { repository.calls.contains(.open) }
    repository.publish(items)
    await waitUntil { viewModel.state == .loaded(items) }
    viewModel.isFollowingLive = false
    show(viewModel)
    await waitUntil { viewModel.isFollowingLive }
    return (viewModel, repository, task)
  }

  private func close(_ repository: FakeTimelineRepository, _ task: Task<Void, Never>) async {
    window.isHidden = true
    window.rootViewController = nil
    repository.finish()
    await task.value
  }

  private func pages(_ repository: FakeTimelineRepository) -> Int {
    repository.calls.filter { $0 == .loadOlder }.count
  }

  @Test func aShortListThatLostItsStartAsksForOlderMessages() async {
    let (viewModel, repository, task) = await open([start, message])
    #expect(pages(repository) == 0)

    repository.publish([message])

    await waitUntil { viewModel.isHistoryPaused }
    #expect(pages(repository) == 3)
    await close(repository, task)
  }

  private func messages(_ count: Int) -> [TimelineItem] {
    (1...count).map { index in
      TimelineItem(
        id: "\(index)",
        kind: .message(
          TimelineMessage(
            eventId: "$\(index)", senderId: "@bob:example.org", senderName: "Bob", isOwn: false,
            date: Date(timeIntervalSince1970: 1_700_000_000), body: .text("hello"))))
    }
  }

  private func openNearTheTop(
    unreadInstead: Bool = false, inNavigation: Bool = false, topRows: [TimelineItem] = [],
    visibleRows: VisibleRows = VisibleRows()
  ) async -> (RoomViewModel, FakeTimelineRepository, Task<Void, Never>) {
    let repository = FakeTimelineRepository()
    let memory = TimelineScrollMemory()
    var list = topRows + messages(30)
    if unreadInstead {
      repository.position = ReadPosition(eventId: "$hidden")
      list.insert(TimelineItem(id: "marker", kind: .readMarker), at: 2)
    } else {
      memory.remember(.message(eventId: "$1"), ofRoom: "!room:example.org")
    }
    let viewModel = RoomViewModel(
      roomId: "!room:example.org", roomName: "Team", repository: repository,
      media: FakeMediaRepository(), scrollMemory: memory)
    viewModel.historyLoading = HistoryLoading(pause: .zero, maxEmptyPagesAtTop: 3)
    viewModel.unreadHoldLimit = .seconds(600)
    let task = Task { await viewModel.start() }
    await waitUntil { repository.calls.contains(.open) }
    repository.publish(list)
    await waitUntil { viewModel.restoreTarget != nil }
    show(viewModel, inNavigation: inNavigation, visibleRows: visibleRows)
    await waitUntil { viewModel.restoreTarget == nil && !viewModel.isFollowingLive }
    return (viewModel, repository, task)
  }

  @Test(arguments: [false, true])
  func aReaderWhoStaysAtTheTopGetsPageAfterPage(pressesTheButton: Bool) async {
    let (viewModel, repository, task) = await openNearTheTop()

    if pressesTheButton {
      await viewModel.resumeHistory()
    } else {
      viewModel.readerMoved()
    }

    await waitUntil { pages(repository) >= 3 }
    #expect(pages(repository) >= 3)
    await close(repository, task)
  }

  enum TopOfList: CaseIterable {
    case rowKeepingItsName, rowLosingItsName, cutOffRow, dayDivider, buttonRow

    var olderSender: String {
      switch self {
      case .rowKeepingItsName, .dayDivider: "@alice:example.org"
      case .rowLosingItsName, .cutOffRow, .buttonRow: "@bob:example.org"
      }
    }
  }

  private static func scrollView(in view: UIView) -> UIScrollView? {
    if let scroll = view as? UIScrollView { return scroll }
    return view.subviews.lazy.compactMap { Self.scrollView(in: $0) }.first
  }

  private func dayDivider(_ id: String) -> TimelineItem {
    TimelineItem(id: id, kind: .dayDivider(Date(timeIntervalSince1970: 1_700_000_000)))
  }

  private func waitUntilStill(_ layout: () -> [CGFloat]?) async {
    var last: [CGFloat] = []
    var since = ContinuousClock.now
    await waitUntil(within: .seconds(20)) {
      let current = layout() ?? []
      if current.count != last.count || zip(current, last).contains(where: { abs($0 - $1) > 0.5 }) {
        last = current
        since = .now
      }
      return !current.isEmpty && ContinuousClock.now - since >= .milliseconds(500)
    }
  }

  @Test(.serialized, arguments: TopOfList.allCases)
  func anOlderPageDoesNotMoveTheMessagesOnTheScreen(top: TopOfList) async throws {
    let visibleRows = VisibleRows()
    visibleRows.tracksFrames = true
    let (_, repository, task) = await openNearTheTop(
      inNavigation: true, topRows: top == .dayDivider ? [dayDivider("day")] : [],
      visibleRows: visibleRows)
    let scroll = try #require(window.rootViewController.flatMap { Self.scrollView(in: $0.view) })
    let inset = scroll.adjustedContentInset.top
    let topRow = try #require(visibleRows.frames[top == .dayDivider ? "day" : "1"])
    let offset =
      switch top {
      case .buttonRow: -inset
      case .cutOffRow: topRow.minY - inset + 20
      case .rowKeepingItsName, .rowLosingItsName, .dayDivider: topRow.minY - inset
      }
    scroll.setContentOffset(CGPoint(x: 0, y: offset), animated: false)

    let read = top == .dayDivider ? "1" : "2"
    func layout(below firstTop: CGFloat, _ readTop: CGFloat) -> [CGFloat]? {
      guard let first = visibleRows.frames["1"], let row = visibleRows.frames[read],
        first.minY > firstTop, row.minY > readTop
      else { return nil }
      return [first.minY, first.height, row.minY, scroll.contentOffset.y]
    }
    await waitUntilStill { layout(below: -.infinity, -.infinity) }
    let first = try #require(visibleRows.frames["1"])
    let readTop = try #require(visibleRows.frames[read]).minY
    func onScreen() -> CGFloat {
      (visibleRows.frames[read]?.minY ?? .infinity) - scroll.contentOffset.y - inset
    }
    let before = onScreen()
    let older = (1...20).map { index in
      TimelineItem(
        id: "o\(index)",
        kind: .message(
          TimelineMessage(
            eventId: "$o\(index)", senderId: top.olderSender, senderName: "Older", isOwn: false,
            date: Date(timeIntervalSince1970: 1_700_000_000), body: .text("older"))))
    }
    let olderDivider = top == .dayDivider ? [dayDivider("earlier day")] : []

    repository.publish(olderDivider + older + messages(30))

    await waitUntilStill { layout(below: first.minY + 100, readTop + 100) }
    let height = try #require(visibleRows.frames["1"]).height
    let lost = first.height - height
    let losesItsName = lost > 1
    #expect(
      losesItsName == (top.olderSender == "@bob:example.org"), "\(first.height) \(height)")
    #expect(
      abs(onScreen() - before) <= (losesItsName ? lost / 2 + 0.5 : 2),
      "\(before) \(onScreen()) \(first.height) \(height)")
    await close(repository, task)
  }

  @Test func onePressAtTheTopLoadsOnePageAndKeepsTheMessageBeingRead() async throws {
    let visibleRows = VisibleRows()
    visibleRows.tracksFrames = true
    let (viewModel, repository, task) = await openNearTheTop(
      inNavigation: true, visibleRows: visibleRows)
    let scroll = try #require(window.rootViewController.flatMap { Self.scrollView(in: $0.view) })
    let inset = scroll.adjustedContentInset.top
    scroll.setContentOffset(CGPoint(x: 0, y: -inset), animated: false)

    let shown = messages(30)
    let older = (1...200).map { index in
      TimelineItem(
        id: "o\(index)",
        kind: .message(
          TimelineMessage(
            eventId: "$o\(index)", senderId: "@bob:example.org", senderName: "Bob", isOwn: false,
            date: Date(timeIntervalSince1970: 1_700_000_000), body: .text("older"))))
    }
    let answered = OSAllocatedUnfairLock(initialState: 0)
    repository.beforeOlderAnswers = {
      let page = answered.withLock { count in
        count += 1
        return count
      }
      if page <= 10 { repository.publish(older.suffix(page * 20) + shown) }
    }
    func layout() -> [CGFloat]? {
      guard let row = visibleRows.frames["2"] else { return nil }
      return [
        row.minY, scroll.contentOffset.y, CGFloat(viewModel.rows.count), CGFloat(pages(repository)),
      ]
    }
    await waitUntilStill { layout() }
    let firstHeight = try #require(visibleRows.frames["1"]).height
    func onScreen() -> CGFloat {
      (visibleRows.frames["2"]?.minY ?? .infinity) - scroll.contentOffset.y - inset
    }
    let before = onScreen()
    #expect(pages(repository) == 0)

    await viewModel.resumeHistory()
    await waitUntilStill { viewModel.rows.count > 30 ? layout() : nil }

    let lost = firstHeight - (visibleRows.frames["1"]?.height ?? firstHeight)
    #expect(pages(repository) == 1)
    #expect(
      abs(onScreen() - before) <= lost / 2 + 0.5,
      "pages \(pages(repository)) moved \(before) \(onScreen()) lost \(lost)")
    await close(repository, task)
  }

  @Test func openingALongRoomAsksForNoPage() async {
    let (_, repository, task) = await open(messages(30))

    #expect(pages(repository) == 0)
    await close(repository, task)
  }

  @Test(arguments: [false, true])
  func openingOnASavedOrUnreadPlaceAsksForNoPage(isUnread: Bool) async {
    let (_, repository, task) = await openNearTheTop(unreadInstead: isUnread)

    #expect(pages(repository) == 0)
    await close(repository, task)
  }

  @Test(arguments: [false, true])
  func pagingStopsInTheBackgroundAndUnderAnotherScreen(isCovered: Bool) async throws {
    let (viewModel, repository, task) = await openNearTheTop(inNavigation: true)
    let (held, release) = AsyncStream<Void>.makeStream()
    let cancelled = OSAllocatedUnfairLock(initialState: false)
    repository.beforeOlderAnswers = {
      for await _ in held {}
      if Task.isCancelled { cancelled.withLock { $0 = true } }
    }
    let stack = try #require(window.rootViewController as? UINavigationController)
    viewModel.readerMoved()
    await waitUntil { pages(repository) == 1 }

    if isCovered {
      stack.pushViewController(UIViewController(), animated: false)
    } else {
      viewModel.isSceneActive = false
    }
    window.layoutIfNeeded()

    await waitUntil { cancelled.withLock { $0 } }
    await waitUntil { !viewModel.isLoadingOlder }
    #expect(pages(repository) == 1)
    release.finish()
    await close(repository, task)
  }

  @Test func aMessageArrivingInAnEmptyListDoesNotStopThePaging() async {
    let (held, release) = AsyncStream<Void>.makeStream()
    let (viewModel, repository, task) = await open([]) { for await _ in held {} }
    await waitUntil { pages(repository) == 1 }

    repository.publish([message])
    await waitUntil { viewModel.state == .loaded([message]) }
    window.layoutIfNeeded()
    release.finish()

    await waitUntil { viewModel.isHistoryPaused }
    #expect(pages(repository) == 3)
    await close(repository, task)
  }
}
