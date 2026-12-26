import Domain
import DomainTestSupport
import Testing

@testable import Room

@MainActor
struct CallBannerLiveTests {
  private actor SlowCalls: RoomCallRepository {
    nonisolated let states: AsyncStream<RoomCallState>
    nonisolated let feed: AsyncStream<RoomCallState>.Continuation
    private(set) var asked: [[String]] = []
    private var waiting: [Int: CheckedContinuation<[CallParticipant], Never>] = [:]
    private var available: Bool

    init(available: Bool = true) {
      self.available = available
      (states, feed) = AsyncStream<RoomCallState>.makeStream()
    }

    func isAvailable() async -> Bool { available }

    func becomeAvailable() { available = true }

    func callStates(roomId: String) async -> AsyncStream<RoomCallState> { states }

    func participants(roomId: String, userIds: [String]) async -> [CallParticipant] {
      let index = asked.count
      asked.append(userIds)
      return await withCheckedContinuation { waiting[index] = $0 }
    }

    func answer(_ index: Int, resolved: Bool = true, name: String = "Alice") {
      let faces = asked[index].map {
        CallParticipant(id: $0, displayName: resolved ? name : nil, isResolved: resolved)
      }
      waiting.removeValue(forKey: index)?.resume(returning: faces)
    }

    func availability() async -> CallAvailability {
      await isAvailable() ? .available : .unknown
    }

    func passiveAvailability() async -> CallAvailability { await availability() }

    func decline(roomId: String, notificationEventId: String) async {}

    func runningCallIsVoice(roomId: String) async -> Bool? { nil }

    func runningCallWindow(roomId: String) async -> RunningCallWindow? { nil }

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

  private static let live = RoomCallState(isActive: true, participants: ["@alice:x"])

  private func watching(_ calls: SlowCalls) -> (RoomCallViewModel, Task<Void, Never>) {
    let viewModel = RoomCallViewModel(roomId: "!r", repository: calls, center: CallCenter())
    return (viewModel, Task { await viewModel.watch() })
  }

  private func asked(_ calls: SlowCalls, _ count: Int) async {
    await waitUntil { await calls.asked.count == count }
  }

  @Test func theCallEndsDuringASlowLoad() async {
    let calls = SlowCalls()
    let (viewModel, task) = watching(calls)
    defer { task.cancel() }
    calls.feed.yield(Self.live)
    await asked(calls, 1)
    #expect(viewModel.bannerLabel == "Call in progress, 1 person. Join")

    calls.feed.yield(.idle)
    await waitUntil { !viewModel.isLive }

    await calls.answer(0)
    #expect(viewModel.faces.isEmpty)
  }

  @Test func theOlderLoadIsDroppedAfterARestart() async {
    let calls = SlowCalls()
    let (viewModel, task) = watching(calls)
    defer { task.cancel() }
    calls.feed.yield(Self.live)
    await asked(calls, 1)
    calls.feed.yield(.idle)
    await waitUntil { !viewModel.isLive }
    calls.feed.yield(Self.live)
    await asked(calls, 2)

    await calls.answer(1, name: "New")
    await waitUntil { viewModel.faces.map(\.name) == ["New"] }
    await calls.answer(0, name: "Old")
    for _ in 0..<20 { await Task.yield() }

    #expect(viewModel.faces.map(\.name) == ["New"])
  }

  @Test func aFailedLookupIsTriedAgainAtTheNextState() async {
    let calls = SlowCalls()
    let (viewModel, task) = watching(calls)
    defer { task.cancel() }
    calls.feed.yield(Self.live)
    await asked(calls, 1)
    await calls.answer(0, resolved: false)
    await waitUntil { viewModel.faces.map(\.name) == ["@alice:x"] }

    calls.feed.yield(Self.live)
    await asked(calls, 2)
    await calls.answer(1)

    await waitUntil { viewModel.faces.map(\.name) == ["Alice"] }
  }

  @Test func anOpenRoomAsksAgainWhenACallShowsUp() async {
    let calls = SlowCalls(available: false)
    let (viewModel, task) = watching(calls)
    defer { task.cancel() }
    await viewModel.load()
    #expect(!viewModel.isAvailable)

    await calls.becomeAvailable()
    calls.feed.yield(Self.live)

    await waitUntil { viewModel.isAvailable }
    await asked(calls, 1)
    await calls.answer(0)
  }
}
