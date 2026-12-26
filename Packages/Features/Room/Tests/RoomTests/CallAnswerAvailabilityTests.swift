import Domain
import DomainTestSupport
import Testing

@testable import Room

@MainActor
struct CallAnswerAvailabilityTests {
  private actor LateCalls: RoomCallRepository {
    private var available = false
    private(set) var asked = 0
    private(set) var opened: [CallIntent] = []
    private(set) var namesAsked = 0

    func isAvailable() async -> Bool {
      asked += 1
      return available
    }

    func becomeAvailable() { available = true }

    func callStates(roomId: String) async -> AsyncStream<RoomCallState> {
      AsyncStream { continuation in
        continuation.yield(RoomCallState(isActive: true, participants: ["@alice:x"]))
        continuation.finish()
      }
    }

    func participants(roomId: String, userIds: [String]) async -> [CallParticipant] {
      namesAsked += 1
      return userIds.map { CallParticipant(id: $0) }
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
      opened.append(intent)
      throw .notAllowed
    }
  }

  private let calls = LateCalls()
  private let center = CallCenter()

  private func room() -> RoomCallViewModel {
    RoomCallViewModel(
      roomId: "!r", repository: calls, center: center, answerRetry: .milliseconds(1))
  }

  @Test func answeringAfterAFailedLookupJoins() async {
    center.pendingJoinRoomId = "!r"
    let room = room()
    await room.load()
    await calls.becomeAvailable()

    await room.joinIfAnswered(title: "Room")

    #expect(await calls.opened == [.join])
  }

  @Test func callingBackAfterAFailedLookupStartsTheCall() async {
    let room = room()
    await room.load()
    await calls.becomeAvailable()
    center.requestCallBack(roomId: "!r")

    await room.joinIfAnswered(title: "Room")

    #expect(await calls.opened == [.start])
  }

  @Test func aPendingAnswerIsJoinedWhenCallsBecomeAvailableLater() async {
    center.pendingJoinRoomId = "!r"
    let room = room()
    let joining = Task { await room.joinWhenAvailable(title: "Room") }
    defer { joining.cancel() }
    await waitUntil { await calls.asked >= 2 }
    #expect(await calls.opened.isEmpty)

    await calls.becomeAvailable()

    await waitUntil { await calls.opened == [.join] }
    #expect(center.pendingJoinRoomId == nil)
  }

  @Test func noNamesAreAskedOfAServerWithoutCalls() async {
    let room = room()
    await room.load()

    await room.watch()
    await waitUntil { await calls.asked >= 2 }

    #expect(await calls.namesAsked == 0)
  }
}
