import Domain
import DomainTestSupport
import Foundation
import Testing

@testable import Room

@MainActor
struct CallRowTests {
  private actor Calls: RoomCallRepository {
    nonisolated let states: AsyncStream<RoomCallState>
    nonisolated let feed: AsyncStream<RoomCallState>.Continuation
    private let window: RunningCallWindow?

    init(window: RunningCallWindow?) {
      self.window = window
      (states, feed) = AsyncStream<RoomCallState>.makeStream()
    }

    func isAvailable() async -> Bool { true }

    func callStates(roomId: String) async -> AsyncStream<RoomCallState> { states }

    func runningCallWindow(roomId: String) async -> RunningCallWindow? { window }

    func open(roomId: String, intent: CallIntent, presentation: CallPresentation)
      async throws(RoomCallError)
      -> any CallWidgetSession
    {
      throw .notAllowed
    }
  }

  private static let live = RoomCallState(isActive: true, participants: ["@alice:x"])

  private func call(
    at seconds: TimeInterval, isOwn: Bool = false, declinedByOwn: Bool = false,
    declinedByOthers: Bool = false
  ) -> TimelineCall {
    TimelineCall(
      senderName: "Alice", isOwn: isOwn, date: Date(timeIntervalSince1970: seconds),
      media: .video, isDeclinedByOwnUser: declinedByOwn, isDeclinedByOthers: declinedByOthers)
  }

  private func ring(_ id: String, at seconds: TimeInterval) -> TimelineItem {
    TimelineItem(id: id, kind: .call(call(at: seconds)))
  }

  private func watching(_ window: RunningCallWindow?) async -> (
    RoomCallViewModel, Task<Void, Never>
  ) {
    let calls = Calls(window: window)
    let viewModel = RoomCallViewModel(roomId: "!r", repository: calls, center: CallCenter())
    await viewModel.load()
    let task = Task { await viewModel.watch() }
    calls.feed.yield(Self.live)
    return (viewModel, task)
  }

  @Test func theRingOfTheRunningCallIsLiveAndAnOlderOneIsNot() async {
    let started = Date()
    let (viewModel, task) = await watching(
      RunningCallWindow(startedAt: started, expiresAt: started.addingTimeInterval(3_600)))
    defer { task.cancel() }

    await waitUntil { viewModel.isLive(ringSentAt: started) }

    #expect(!viewModel.isLive(ringSentAt: started.addingTimeInterval(-3_600)))
    #expect(viewModel.canJoinFromTimeline)
  }

  @Test func aCallWhoseMembershipsRanOutIsNotLive() async {
    let ended = Date(timeIntervalSinceNow: -60)
    let (viewModel, task) = await watching(
      RunningCallWindow(startedAt: ended, expiresAt: ended))
    defer { task.cancel() }

    await waitUntil { viewModel.state.isActive && !viewModel.isLive }

    #expect(!viewModel.canJoinFromTimeline)
  }

  @Test func theRowSaysOnlyWhatTheEventsProve() {
    let plain = CallRowText(call: call(at: 0), isLive: false, isDirect: true)
    #expect(plain.title == "Alice started a video call")
    #expect(plain.status == nil)
    #expect(
      CallRowText(call: call(at: 0), isLive: true, isDirect: true).status == "Call in progress")
    #expect(
      CallRowText(call: call(at: 0, declinedByOwn: true), isLive: false, isDirect: false).status
        == "You declined the call")
    let declined = call(at: 0, isOwn: true, declinedByOthers: true)
    #expect(CallRowText(call: declined, isLive: false, isDirect: true).status == "Call declined")
    #expect(CallRowText(call: declined, isLive: false, isDirect: false).status == nil)
  }

  @Test func ringsSentAtOnceAreOneRowAlsoAfterAnUpdate() {
    let first = [ring("a", at: 0)]
    let both = first + [ring("b", at: 2)]

    #expect(TimelineRows.rows(from: both).map(\.id) == ["b"])
    let updated = TimelineRows.publish(both, reusing: TimelineRows.publish(first))
    #expect(updated.rows.map(\.id) == ["b"])
    #expect(updated.itemCounts == [2])
  }

  @Test func aLaterCallKeepsItsOwnRow() {
    let rows = TimelineRows.rows(from: [ring("a", at: 0), ring("b", at: 600)])

    #expect(rows.map(\.id) == ["a", "b"])
  }
}
