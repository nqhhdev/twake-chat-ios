import Domain
import Foundation
import Testing

@testable import Room
@testable import TwakeChat

@MainActor
struct RecordedRoomCallsTests {
  private actor RunningCalls: RoomCallRepository {
    nonisolated let states: AsyncStream<RoomCallState>
    nonisolated let feed: AsyncStream<RoomCallState>.Continuation
    private var window: RunningCallWindow?
    private let isVoice: Bool?

    init(window: RunningCallWindow? = nil, isVoice: Bool? = nil) {
      self.window = window
      self.isVoice = isVoice
      (states, feed) = AsyncStream<RoomCallState>.makeStream()
    }

    func set(_ window: RunningCallWindow) { self.window = window }
    func isAvailable() async -> Bool { true }
    func availability() async -> CallAvailability { .available }
    func passiveAvailability() async -> CallAvailability { .available }
    func decline(roomId: String, notificationEventId: String) async {}
    func callStates(roomId: String) async -> AsyncStream<RoomCallState> { states }
    func runningCallIsVoice(roomId: String) async -> Bool? { isVoice }
    func runningCallWindow(roomId: String) async -> RunningCallWindow? { window }
    func participants(roomId: String, userIds: [String]) async -> [CallParticipant] { [] }
    func incomingRingSignals(roomId: String, ringEventId: String) async -> IncomingRingWatch {
      IncomingRingWatch(signals: AsyncStream { $0.finish() }) {}
    }
    func open(roomId: String, intent: CallIntent, presentation: CallPresentation)
      async throws(RoomCallError)
      -> any CallWidgetSession
    {
      throw .unavailable
    }
  }

  @Test(arguments: [true, false])
  func theRunningCallReachesTheApp(isVoice: Bool) async {
    let window = RunningCallWindow(startedAt: Date(), expiresAt: Date(timeIntervalSinceNow: 60))
    let calls = RecordedRoomCalls(
      base: RunningCalls(window: window, isVoice: isVoice), record: { _ in })

    #expect(await calls.runningCallWindow(roomId: "!r") == window)
    #expect(await calls.runningCallIsVoice(roomId: "!r") == isVoice)
  }

  @Test func aCallStartingInAnOpenChatIsLiveUntilItExpires() async throws {
    let rang = Date()
    let base = RunningCalls(
      window: RunningCallWindow(startedAt: rang, expiresAt: rang.addingTimeInterval(3_600)))
    let viewModel = RoomCallViewModel(
      roomId: "!r", repository: RecordedRoomCalls(base: base, record: { _ in }),
      center: CallCenter())
    let task = Task { await viewModel.watch() }
    defer { task.cancel() }
    base.feed.yield(.idle)
    base.feed.yield(RoomCallState(isActive: true, participants: ["@alice:x"]))

    try await wait { viewModel.isLive(ringSentAt: rang) }

    await base.set(
      RunningCallWindow(startedAt: rang, expiresAt: Date(timeIntervalSinceNow: 1)))
    base.feed.yield(RoomCallState(isActive: true, participants: ["@alice:x", "@bob:x"]))

    try await wait { !viewModel.isLive }

    #expect(viewModel.state.isActive)
    #expect(!viewModel.isLive(ringSentAt: rang))
  }

  private func wait(until condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(60)
    while !condition() {
      try #require(ContinuousClock.now < deadline)
      try await Task.sleep(for: .milliseconds(10))
    }
  }
}
