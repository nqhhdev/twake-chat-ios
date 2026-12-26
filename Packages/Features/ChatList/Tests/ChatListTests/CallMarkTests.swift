import ChatListTestSupport
import Domain
import DomainTestSupport
import Testing

@testable import ChatList

@MainActor
struct CallMarkTests {
  private actor FakeCalls: RoomCallRepository {
    private var available: Bool
    private(set) var asked = 0

    init(available: Bool) { self.available = available }

    func isAvailable() async -> Bool {
      asked += 1
      return available
    }

    func becomeAvailable() { available = true }

    func callStates(roomId: String) async -> AsyncStream<RoomCallState> {
      AsyncStream { $0.finish() }
    }

    func availability() async -> CallAvailability {
      await isAvailable() ? .available : .unknown
    }

    func passiveAvailability() async -> CallAvailability { await availability() }

    func decline(roomId: String, notificationEventId: String) async {}

    func runningCallIsVoice(roomId: String) async -> Bool? { nil }

    func runningCallWindow(roomId: String) async -> RunningCallWindow? { nil }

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

  private let repository = FakeRoomListRepository()

  private func room(
    hasActiveCall: Bool, isInvite: Bool = false, isArchived: Bool = false, isSpace: Bool = false,
    isMuted: Bool = false
  ) -> RoomSummary {
    RoomSummary(
      id: "!r:example.org", name: "Team", lastMessageText: nil, lastMessageSender: nil,
      lastActivity: nil, isInvite: isInvite, isMuted: isMuted, isArchived: isArchived,
      isSpace: isSpace, hasActiveCall: hasActiveCall)
  }

  @Test func theLastRingReadsAsACall() {
    func preview(_ kind: RoomSummary.MessageKind, live: Bool = false) -> String? {
      ChatListViewModel.preview(
        of: RoomSummary(
          id: "!r:example.org", name: "Team", lastMessageText: nil, lastMessageSender: "Alice",
          lastActivity: nil, lastMessageKind: kind, hasActiveCall: live))
    }

    #expect(preview(.voiceCall) == "Alice: Voice call")
    #expect(preview(.videoCall) == "Alice: Video call")
    #expect(preview(.call) == "Alice: Call")
    #expect(preview(.videoCall, live: true) == "Alice: Call in progress")
  }

  private func viewModel(_ calls: FakeCalls) -> ChatListViewModel {
    ChatListViewModel(repository: repository, calls: calls, logOut: { true })
  }

  private func shows(_ viewModel: ChatListViewModel) -> Bool {
    viewModel.visibleRooms.first.map { viewModel.showsCall(in: $0) } ?? false
  }

  @Test func theMarkComesAndGoesWithTheList() async {
    let viewModel = viewModel(FakeCalls(available: true))
    let started = Task { await viewModel.start() }
    defer { started.cancel() }
    await waitUntil { repository.isStarted }

    repository.send([room(hasActiveCall: true)])
    await waitUntil { shows(viewModel) }

    repository.send([room(hasActiveCall: false)])
    await waitUntil { !shows(viewModel) }
  }

  @Test func thereIsNoMarkWhenCallsAreNotAvailable() async {
    let calls = FakeCalls(available: false)
    let viewModel = viewModel(calls)
    let started = Task { await viewModel.start() }
    defer { started.cancel() }
    await waitUntil { repository.isStarted }

    repository.send([room(hasActiveCall: true)])
    await waitUntil { viewModel.visibleRooms.count == 1 }

    #expect(!shows(viewModel))
  }

  @Test func availabilityIsAskedAgainWhenACallShowsUp() async {
    let calls = FakeCalls(available: false)
    let viewModel = viewModel(calls)
    let started = Task { await viewModel.start() }
    defer { started.cancel() }
    await waitUntil { repository.isStarted }
    while await calls.asked == 0 { await Task.yield() }

    await calls.becomeAvailable()
    var round = 0
    await waitUntil {
      round += 1
      repository.send([room(hasActiveCall: true, isMuted: round.isMultiple(of: 2))])
      return shows(viewModel)
    }
  }

  @Test func anInvitationAnArchivedChatAndASpaceHaveNoMark() async {
    let viewModel = viewModel(FakeCalls(available: true))
    viewModel.isInCall = { _ in true }
    let started = Task { await viewModel.start() }
    defer { started.cancel() }
    await waitUntil { viewModel.showsCall(in: room(hasActiveCall: true)) }

    #expect(viewModel.showsCall(in: room(hasActiveCall: true, isMuted: true)))
    #expect(!viewModel.showsCall(in: room(hasActiveCall: true, isInvite: true)))
    #expect(!viewModel.showsCall(in: room(hasActiveCall: true, isArchived: true)))
    #expect(!viewModel.showsCall(in: room(hasActiveCall: true, isSpace: true)))
  }

  @Test func theOwnCallMarksTheRowAsItShowsTheBanner() async {
    let viewModel = viewModel(FakeCalls(available: true))
    viewModel.isInCall = { $0 == "!r:example.org" }
    let started = Task { await viewModel.start() }
    defer { started.cancel() }

    await waitUntil { viewModel.showsCall(in: room(hasActiveCall: false)) }
  }

  @Test func anUnchangedRoomIsNotRebuilt() async {
    let viewModel = viewModel(FakeCalls(available: true))
    let started = Task { await viewModel.start() }
    defer { started.cancel() }
    await waitUntil { repository.isStarted }
    repository.send([room(hasActiveCall: true)])
    await waitUntil { shows(viewModel) }
    let builds = viewModel.sectionBuilds

    repository.send([room(hasActiveCall: true)])
    repository.send([room(hasActiveCall: false)])
    await waitUntil { !shows(viewModel) }

    #expect(viewModel.sectionBuilds == builds + 1)
  }
}
