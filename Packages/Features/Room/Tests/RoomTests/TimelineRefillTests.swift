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
    unreadInstead: Bool = false, inNavigation: Bool = false,
    visibleRows: VisibleRows = VisibleRows()
  ) async -> (RoomViewModel, FakeTimelineRepository, Task<Void, Never>) {
    let repository = FakeTimelineRepository()
    let memory = TimelineScrollMemory()
    var list = messages(30)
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

  enum Place: CaseIterable {
    case atTheSavedPlace, atOffsetZero, belowTheButton, cutOffAtTheTop
  }

  private static func scrollView(in view: UIView) -> UIScrollView? {
    if let scroll = view as? UIScrollView { return scroll }
    return view.subviews.lazy.compactMap { Self.scrollView(in: $0) }.first
  }

  @Test func probesAnOlderPage() async throws {
    var lines: [String] = []
    let variants = [
      "asNow", "center", "bottom", "centerNearTop", "bottomNearTop",
    ]
    for variant in variants {
      for place in [Place.atOffsetZero, .belowTheButton, .cutOffAtTheTop] {
        ScrollProbe.variant = variant
        let visibleRows = VisibleRows()
        let (_, repository, task) = await openNearTheTop(
          inNavigation: true, visibleRows: visibleRows)
        try await Task.sleep(for: .milliseconds(500))
        let scroll = try #require(
          window.rootViewController.flatMap { Self.scrollView(in: $0.view) })
        let inset = scroll.adjustedContentInset.top
        let firstTop = try #require(visibleRows.frames["1"]).minY - inset
        let offset =
          switch place {
          case .belowTheButton: -inset
          case .cutOffAtTheTop: firstTop + 20
          case .atOffsetZero, .atTheSavedPlace: firstTop
          }
        let restored = Int(firstTop + inset - visibleRows.viewport.minY)
        scroll.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
        try await Task.sleep(for: .milliseconds(500))
        func rows() -> String {
          ["1", "2", "5"].map { id in
            let frame = visibleRows.frames[id] ?? .zero
            return "\(id):\(Int(frame.minY - visibleRows.viewport.minY))/\(Int(frame.height))"
          }.joined(separator: " ")
        }
        let before = rows()
        let older = (1...20).map { index in
          TimelineItem(
            id: "o\(index)",
            kind: .message(
              TimelineMessage(
                eventId: "$o\(index)", senderId: "@bob:example.org", senderName: "Bob",
                isOwn: false, date: Date(timeIntervalSince1970: 1_700_000_000),
                body: .text("older"))))
        }
        repository.publish(older + messages(30))
        try await Task.sleep(for: .seconds(2))
        lines.append("\(variant) \(place) r\(restored) [\(before)] -> [\(rows())]")
        await close(repository, task)
      }
    }
    ScrollProbe.variant = ""
    Issue.record("PROBE\n\(lines.joined(separator: "\n"))")
  }

  @Test(arguments: Place.allCases)
  func anOlderPageDoesNotMoveTheMessagesOnTheScreen(place: Place) async throws {
    let visibleRows = VisibleRows()
    let (viewModel, repository, task) = await openNearTheTop(
      inNavigation: true, visibleRows: visibleRows)
    let scroll = try #require(window.rootViewController.flatMap { Self.scrollView(in: $0.view) })
    let inset = scroll.adjustedContentInset.top
    if place != .atTheSavedPlace {
      let firstTop = try #require(visibleRows.frames["1"]).minY - inset
      let offset =
        switch place {
        case .belowTheButton: -inset
        case .cutOffAtTheTop: firstTop + 20
        case .atOffsetZero, .atTheSavedPlace: firstTop
        }
      scroll.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
      await waitUntil { abs(visibleRows.viewport.minY - (offset + inset)) < 1 }
    }
    func onScreen() -> CGFloat {
      (visibleRows.frames["2"]?.minY ?? .infinity) - visibleRows.viewport.minY
    }
    let before = onScreen()
    let secondTop = try #require(visibleRows.frames["2"]).minY
    let older = (1...20).map { index in
      TimelineItem(
        id: "o\(index)",
        kind: .message(
          TimelineMessage(
            eventId: "$o\(index)", senderId: "@bob:example.org", senderName: "Bob", isOwn: false,
            date: Date(timeIntervalSince1970: 1_700_000_000), body: .text("older"))))
    }

    repository.publish(older + messages(30))

    await waitUntil(within: .seconds(20)) {
      (visibleRows.frames["2"]?.minY ?? secondTop) > secondTop + 100 && abs(onScreen() - before) < 1
    }
    #expect(
      abs(onScreen() - before) < 1,
      "\(before) \(onScreen()) \(visibleRows.viewport) \(inset) \(viewModel.rows.count)")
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
