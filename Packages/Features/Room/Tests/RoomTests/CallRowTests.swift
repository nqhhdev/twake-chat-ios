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
    private var window: RunningCallWindow?

    init(window: RunningCallWindow?) {
      self.window = window
      (states, feed) = AsyncStream<RoomCallState>.makeStream()
    }

    func isAvailable() async -> Bool { true }

    func callStates(roomId: String) async -> AsyncStream<RoomCallState> { states }

    func runningCallWindow(roomId: String) async -> RunningCallWindow? { window }

    func set(_ window: RunningCallWindow) { self.window = window }

    func availability() async -> CallAvailability {
      await isAvailable() ? .available : .unknown
    }

    func passiveAvailability() async -> CallAvailability { await availability() }

    func decline(roomId: String, notificationEventId: String) async {}

    func runningCallIsVoice(roomId: String) async -> Bool? { nil }

    func participants(roomId: String, userIds: [String]) async -> [CallParticipant] {
      userIds.map { CallParticipant(id: $0) }
    }

    func incomingRingSignals(roomId: String, ringEventId: String) async -> IncomingRingWatch {
      IncomingRingWatch(signals: AsyncStream { $0.finish() }) {}
    }

    func open(roomId: String, intent: CallIntent, presentation: CallPresentation)
      async throws(RoomCallError)
      -> any CallWidgetSession
    {
      throw .notAllowed
    }
  }

  private final class Session: CallWidgetSession {
    let url = URL(string: "https://call.example.org")!
    let userId = "@me:x"
    let widgetId: String? = nil
    func messagesToWidget() async -> AsyncStream<String> { AsyncStream { $0.finish() } }
    func receiveFromWidget(_ message: String) async {}
    func end() async {}
  }

  private static let live = RoomCallState(isActive: true, participants: ["@alice:x"])
  private static let joined = RoomCallState(
    isActive: true, participants: ["@alice:x", "@bob:x"])
  private static let left = RoomCallState(isActive: true, participants: ["@bob:x"])

  private func window(startedAt: Date) -> RunningCallWindow {
    RunningCallWindow(startedAt: startedAt, expiresAt: Date(timeIntervalSinceNow: 3_600))
  }

  private func watching(
    _ calls: Calls, center: CallCenter = CallCenter(), states: [RoomCallState]
  ) async -> (RoomCallViewModel, Task<Void, Never>) {
    let viewModel = RoomCallViewModel(roomId: "!r", repository: calls, center: center)
    await viewModel.load()
    let task = Task { await viewModel.watch() }
    for state in states { calls.feed.yield(state) }
    return (viewModel, task)
  }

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

  @Test func theRingOfTheRunningCallIsLiveAndAnOlderOneIsNot() async {
    let started = Date()
    let calls = Calls(window: window(startedAt: started))
    let (viewModel, task) = await watching(calls, states: [.idle, Self.live])
    defer { task.cancel() }

    await waitUntil { viewModel.isLive(ringSentAt: started) }

    #expect(!viewModel.isLive(ringSentAt: started.addingTimeInterval(-3_600)))
  }

  @Test func theRingStaysLiveWhenTheFirstCallerLeavesAndRejoins() async {
    let rang = Date(timeIntervalSinceNow: -600)
    let calls = Calls(window: window(startedAt: rang))
    let (viewModel, task) = await watching(calls, states: [.idle, Self.live])
    defer { task.cancel() }
    await waitUntil { viewModel.isLive(ringSentAt: rang) }

    await calls.set(window(startedAt: Date(timeIntervalSinceNow: -300)))
    calls.feed.yield(Self.left)
    await waitUntil { viewModel.state == Self.left }
    try? await Task.sleep(for: .milliseconds(50))
    #expect(viewModel.isLive(ringSentAt: rang))

    await calls.set(window(startedAt: Date()))
    calls.feed.yield(Self.joined)
    await waitUntil { viewModel.state == Self.joined }
    try? await Task.sleep(for: .milliseconds(50))
    #expect(viewModel.isLive(ringSentAt: rang))
  }

  @Test func reopenedInTheMiddleOnlyTheNewestRecentRingIsLive() async {
    let rang = Date(timeIntervalSinceNow: -600)
    let older = rang.addingTimeInterval(-600)
    let ancient = Date(timeIntervalSinceNow: -5 * 3_600)
    let calls = Calls(window: window(startedAt: Date(timeIntervalSinceNow: -300)))
    let (viewModel, task) = await watching(calls, states: [Self.left])
    defer { task.cancel() }
    await waitUntil { viewModel.isLive }

    #expect(viewModel.isLive(ringSentAt: rang, newestRingAt: rang))
    #expect(!viewModel.isLive(ringSentAt: older, newestRingAt: rang))
    #expect(!viewModel.isLive(ringSentAt: ancient, newestRingAt: ancient))
  }

  @Test func anOldRingIsNotLiveForANewCallWithoutARing() async {
    let rang = Date(timeIntervalSinceNow: -600)
    let calls = Calls(window: window(startedAt: Date()))
    let (viewModel, task) = await watching(calls, states: [.idle, Self.live])
    defer { task.cancel() }
    await waitUntil { viewModel.isLive }
    try? await Task.sleep(for: .milliseconds(50))

    #expect(!viewModel.isLive(ringSentAt: rang, newestRingAt: rang))
  }

  @Test func aCallWhoseMembershipsRanOutIsNotLive() async {
    let ended = Date(timeIntervalSinceNow: -60)
    let calls = Calls(window: RunningCallWindow(startedAt: ended, expiresAt: ended))
    let (viewModel, task) = await watching(calls, states: [Self.live])
    defer { task.cancel() }

    await waitUntil { viewModel.state.isActive && !viewModel.isLive && viewModel.isAvailable }

    #expect(!viewModel.canJoinFromTimeline)
    #expect(viewModel.headerButtons(isDirect: true) == [.voice, .video])
    #expect(viewModel.headerButtons(isDirect: false) == [.video])
    #expect(viewModel.actionTitle == "Video call")
  }

  @Test func joinShowsForARunningCall() async {
    let started = Date()
    let calls = Calls(window: window(startedAt: started))
    let (viewModel, task) = await watching(calls, states: [Self.live])
    defer { task.cancel() }
    await waitUntil { viewModel.isLive }
    let ring = call(at: started.timeIntervalSince1970)

    #expect(context(viewModel).showsJoin(ring))
    #expect(!context(viewModel, isArchived: true).showsJoin(ring))
  }

  @Test func joinIsHiddenWhileAnotherCallRuns() async {
    let started = Date()
    let center = CallCenter()
    await center.start(
      ActiveCall(session: Session(), title: "Bob"), roomId: "!other", system: nil)
    let calls = Calls(window: window(startedAt: started))
    let (viewModel, task) = await watching(calls, center: center, states: [Self.live])
    defer { task.cancel() }
    await waitUntil { viewModel.isLive }
    let ring = call(at: started.timeIntervalSince1970)

    #expect(context(viewModel).isLive(ring))
    #expect(!context(viewModel).showsJoin(ring))
  }

  @Test func joinIsHiddenForARingWhenNoCallHasMembers() async {
    let calls = Calls(window: nil)
    let (viewModel, task) = await watching(calls, states: [Self.live, .idle])
    defer { task.cancel() }
    await waitUntil { viewModel.state == .idle && viewModel.isAvailable }

    #expect(!context(viewModel).showsJoin(call(at: Date().timeIntervalSince1970)))
  }

  private func context(_ calls: RoomCallViewModel, isArchived: Bool = false) -> CallRowContext {
    CallRowContext(calls: calls, title: "Team", isDirect: false, isArchived: isArchived)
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

  @Test func mergedRingsKeepTheDecline() {
    let declined = TimelineItem(id: "a", kind: .call(call(at: 0, declinedByOwn: true)))

    let rows = TimelineRows.rows(from: [declined, ring("b", at: 2)])

    guard case .other(let item) = rows.first, case .call(let merged) = item.kind else {
      Issue.record("no call row")
      return
    }
    #expect(item.id == "b")
    #expect(merged.isDeclinedByOwnUser)
  }

  @Test func aLaterCallKeepsItsOwnRow() {
    let rows = TimelineRows.rows(from: [ring("a", at: 0), ring("b", at: 600)])

    #expect(rows.map(\.id) == ["a", "b"])
  }
}
