import Domain
import DomainTestSupport
import Testing

@testable import Room

@MainActor
struct CallParticipantsTests {
  private actor FakeCalls: RoomCallRepository {
    private let states: [RoomCallState]
    private(set) var asked: [[String]] = []

    init(_ states: [RoomCallState]) { self.states = states }

    func isAvailable() async -> Bool { true }

    func callStates(roomId: String) async -> AsyncStream<RoomCallState> {
      let states = states
      return AsyncStream { continuation in
        for state in states { continuation.yield(state) }
        continuation.finish()
      }
    }

    func participants(roomId: String, userIds: [String]) async -> [CallParticipant] {
      asked.append(userIds)
      let names = ["@alice:x": "Alice", "@bob:x": "Bob", "@carol:x": "Carol"]
      return userIds.map { CallParticipant(id: $0, displayName: names[$0]) }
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

  private func watched(_ participants: [String]) async -> (RoomCallViewModel, FakeCalls) {
    let calls = FakeCalls([RoomCallState(isActive: true, participants: participants)])
    let viewModel = RoomCallViewModel(roomId: "!r", repository: calls, center: CallCenter())
    await viewModel.watch()
    await waitUntil { viewModel.faces.count == min(Set(participants).count, 3) }
    return (viewModel, calls)
  }

  @Test func aPersonOnTwoDevicesCountsOnce() async {
    let (viewModel, calls) = await watched(["@alice:x", "@alice:x", "@bob:x"])

    #expect(viewModel.participantCount == 2)
    #expect(viewModel.faces.map(\.name) == ["Alice", "Bob"])
    #expect(viewModel.hiddenCount == 0)
    #expect(await calls.asked == [["@alice:x", "@bob:x"]])
  }

  @Test func onlyThreeFacesAreLoadedAndTheRestAreCounted() async {
    let (viewModel, calls) = await watched(
      ["@alice:x", "@bob:x", "@carol:x", "@dan:x", "@erin:x"])

    #expect(await calls.asked == [["@alice:x", "@bob:x", "@carol:x"]])
    #expect(viewModel.hiddenCount == 2)
    #expect(viewModel.bannerLabel == "Call in progress with Alice, Bob and 3 others. Join")
  }

  @Test(arguments: [
    ([String](), "Call in progress. Join"),
    (["@alice:x"], "Call in progress with Alice. Join"),
    (["@alice:x", "@bob:x"], "Call in progress with Alice and Bob. Join"),
    (["@alice:x", "@bob:x", "@carol:x"], "Call in progress with Alice, Bob and 1 other. Join"),
    (
      ["@alice:x", "@bob:x", "@carol:x", "@dan:x"],
      "Call in progress with Alice, Bob and 2 others. Join"
    ),
  ])
  func voiceOverNamesWhoIsInTheCall(participants: [String], label: String) async {
    let (viewModel, _) = await watched(participants)

    #expect(viewModel.bannerLabel == label)
  }

  @Test func aPersonWithoutANameShowsTheirId() async {
    let (viewModel, _) = await watched(["@dan:x"])

    #expect(viewModel.faces.map(\.name) == ["@dan:x"])
  }

  @Test func theBannerGoesWhenTheCallEnds() async {
    let calls = FakeCalls([
      RoomCallState(isActive: true, participants: ["@alice:x"]), .idle,
    ])
    let viewModel = RoomCallViewModel(roomId: "!r", repository: calls, center: CallCenter())

    await viewModel.watch()

    #expect(!viewModel.isLive)
    #expect(viewModel.faces.isEmpty)
  }
}
