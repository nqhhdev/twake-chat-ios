import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import SwiftUI
import Testing
import UIKit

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

  @Test func aReaderWhoStaysAtTheTopGetsPageAfterPage() async throws {
    let messages = (1...60).map { index in
      TimelineItem(
        id: "\(index)",
        kind: .message(
          TimelineMessage(
            eventId: "$\(index)", senderId: "@bob:example.org", senderName: "Bob", isOwn: false,
            date: Date(timeIntervalSince1970: 1_700_000_000), body: .redacted)))
    }
    let (viewModel, repository, task) = await open(messages)
    viewModel.historyLoading = HistoryLoading(pause: .zero, maxEmptyPagesAtTop: 3)
    let scroll = try #require(window.rootViewController.flatMap { Self.scrollView(in: $0.view) })

    scroll.setContentOffset(CGPoint(x: 0, y: -scroll.adjustedContentInset.top), animated: false)
    window.layoutIfNeeded()

    await waitUntil { pages(repository) >= 3 }
    #expect(
      pages(repository) >= 3,
      "offset \(scroll.contentOffset.y), \(scroll.contentSize.height), \(scroll.bounds.height)")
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
