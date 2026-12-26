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

  private func show(_ viewModel: RoomViewModel) {
    window.rootViewController = UIHostingController(
      rootView: TimelineScroll(viewModel: viewModel, bubbleWidth: 300, columnWidth: 361))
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

  @discardableResult
  private func bringNearTheTop() throws -> UIScrollView {
    let scroll = try #require(window.rootViewController.flatMap { Self.scrollView(in: $0.view) })
    window.frame.size.height = scroll.contentSize.height - 200
    window.layoutIfNeeded()
    return scroll
  }

  @Test(arguments: [false, true])
  func aReaderWhoStaysAtTheTopGetsPageAfterPage(pressesTheButton: Bool) async throws {
    let (viewModel, repository, task) = await open(messages(30))
    viewModel.historyLoading = HistoryLoading(pause: .zero, maxEmptyPagesAtTop: 3)
    if !pressesTheButton { viewModel.readerMoved() }

    try bringNearTheTop()
    if pressesTheButton { await viewModel.resumeHistory() }

    await waitUntil { pages(repository) >= 3 }
    #expect(pages(repository) >= 3)
    await close(repository, task)
  }

  @Test func openingALongRoomNearItsTopAsksForNoPageBeforeATouch() async throws {
    let (_, repository, task) = await open(messages(30))

    let scroll = try bringNearTheTop()
    await waitUntil { scroll.contentOffset.y < 400 }

    #expect(pages(repository) == 0)
    await close(repository, task)
  }

  @Test(arguments: [false, true])
  func openingOnASavedOrUnreadPlaceAsksForNoPage(isUnread: Bool) async {
    let repository = FakeTimelineRepository()
    let memory = TimelineScrollMemory()
    var list = messages(30)
    if isUnread {
      repository.position = ReadPosition(eventId: "$hidden")
      list.insert(TimelineItem(id: "marker", kind: .readMarker), at: 2)
    } else {
      memory.remember(.message(eventId: "$1"), ofRoom: "!room:example.org")
    }
    let viewModel = RoomViewModel(
      roomId: "!room:example.org", roomName: "Team", repository: repository,
      media: FakeMediaRepository(), scrollMemory: memory)
    let task = Task { await viewModel.start() }
    await waitUntil { repository.calls.contains(.open) }
    repository.publish(list)
    await waitUntil { viewModel.restoreTarget != nil }
    show(viewModel)
    await waitUntil { viewModel.restoreTarget == nil && !viewModel.isFollowingLive }

    #expect(pages(repository) == 0)
    await close(repository, task)
  }

  @Test(arguments: [false, true])
  func pagingStopsInTheBackgroundAndUnderAnotherScreen(isCovered: Bool) async throws {
    let (viewModel, repository, task) = await open(messages(30))
    let (held, release) = AsyncStream<Void>.makeStream()
    let cancelled = OSAllocatedUnfairLock(initialState: false)
    repository.beforeOlderAnswers = {
      for await _ in held {}
      if Task.isCancelled { cancelled.withLock { $0 = true } }
    }
    let screen = try #require(window.rootViewController)
    let stack = UINavigationController()
    window.rootViewController = stack
    stack.setViewControllers([screen], animated: false)
    window.layoutIfNeeded()
    viewModel.readerMoved()
    try bringNearTheTop()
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

  private static func scrollView(in view: UIView) -> UIScrollView? {
    if let scroll = view as? UIScrollView { return scroll }
    return view.subviews.lazy.compactMap { Self.scrollView(in: $0) }.first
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
