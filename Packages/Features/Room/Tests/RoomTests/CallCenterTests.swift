import Domain
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
@Suite(.serialized)
struct CallCenterTests {
  private final class MemoryStore: CallHistoryStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [CallHistoryRecord] = []

    func records() -> [CallHistoryRecord] {
      lock.lock()
      defer { lock.unlock() }
      return stored
    }

    func remember(_ record: CallHistoryRecord) {
      lock.lock()
      defer { lock.unlock() }
      stored = CallHistoryList.remembering(stored, record)
    }
  }

  private final class SteppingClock: @unchecked Sendable {
    private let lock = NSLock()
    private var dates: [Date]

    init(_ dates: Date...) { self.dates = dates }

    func now() -> Date {
      lock.lock()
      defer { lock.unlock() }
      guard let next = dates.first else { return Date(timeIntervalSince1970: 0) }
      if dates.count > 1 { dates.removeFirst() }
      return next
    }
  }

  private final class FakeSession: CallWidgetSession, @unchecked Sendable {
    let url = URL(string: "https://call.example.org/room")!
    let userId = "@me:example.org"
    let widgetId: String? = nil
    func messagesToWidget() async -> AsyncStream<String> { AsyncStream { $0.finish() } }
    func receiveFromWidget(_ message: String) async {}
    func end() async {}
  }

  private actor FakeCalls: RoomCallRepository {
    var failure: RoomCallError?
    private(set) var opened: [CallIntent] = []
    let session = FakeSession()

    init(failure: RoomCallError? = nil) { self.failure = failure }

    func isAvailable() async -> Bool { true }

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
      opened.append(intent)
      if let failure { throw failure }
      return session
    }
  }

  private final class FakeSystem: CallSystemReporting {
    var onEndedBySystem: (@MainActor (UUID) -> Void)?
    var onMicrophoneMuted: (@MainActor (Bool) -> Void)?
    var onOutputRoute: (@MainActor (CallOutputRoute) -> Void)?
    private(set) var started: [String] = []

    func reportStarted(_ id: UUID, roomId: String, title: String, hasVideo: Bool) async {
      started.append(roomId)
    }
    func reportConnected(_ id: UUID) {}
    func reportEnded(_ id: UUID) async {}
  }

  private func ring(eventId: String = "$ring", voice: Bool = false) -> CallRing {
    CallRing(
      roomId: "!room", eventId: eventId, roomName: "Alice", isVoice: voice,
      expiresAt: Date(timeIntervalSince1970: 1_800_000_000))
  }

  @Test func eachCenterKeepsItsOwnCall() async {
    let first = CallCenter(history: MemoryStore(), now: { Date(timeIntervalSince1970: 1) })
    let second = CallCenter(history: MemoryStore(), now: { Date(timeIntervalSince1970: 2) })
    await first.start(ActiveCall(session: FakeSession(), title: "Alice"), roomId: "!a", system: nil)
    #expect(first.call != nil)
    #expect(first.roomId == "!a")
    #expect(second.call == nil)
    #expect(second.roomId == nil)
  }

  @Test func endingACallStoresTheInjectedTimes() async {
    let started = Date(timeIntervalSince1970: 1_700_000_000)
    let ended = Date(timeIntervalSince1970: 1_700_000_120)
    let clock = SteppingClock(started, ended)
    let store = MemoryStore()
    let center = CallCenter(history: store, now: clock.now)
    await center.start(
      ActiveCall(session: FakeSession(), title: "Alice"), roomId: "!room", system: nil)
    await center.end()
    let listed = store.records()
    #expect(listed.count == 1)
    #expect(listed[0].startedAt == started)
    #expect(listed[0].endedAt == ended)
    #expect(listed[0].outcome == .outgoing)
    #expect(listed[0].hasVideo)
  }

  @Test func aVoiceCallIsStoredWithoutVideo() async {
    let store = MemoryStore()
    let center = CallCenter(history: store, now: { Date(timeIntervalSince1970: 10) })
    await center.start(
      ActiveCall(session: FakeSession(), title: "Alice"), roomId: "!room", system: nil,
      hasVideo: false)
    await center.end()
    #expect(store.records().map(\.hasVideo) == [false])
  }

  @Test func aMissedOrDeclinedRingUsesTheInjectedClock() {
    let missedAt = Date(timeIntervalSince1970: 1_700_000_300)
    let declinedAt = Date(timeIntervalSince1970: 1_700_000_400)
    let clock = SteppingClock(missedAt, declinedAt, Date(timeIntervalSince1970: 9))
    let store = MemoryStore()
    let center = CallCenter(history: store, now: clock.now)
    center.noteRing(ring(), outcome: .missed)
    center.noteRing(ring(eventId: "$other", voice: true), outcome: .declined)
    center.noteRing(ring(eventId: "$ignored"), outcome: .outgoing)
    center.noteRing(ring(eventId: "$also"), outcome: .incoming)
    let listed = CallHistoryList.recent(store.records())
    #expect(listed.map(\.outcome) == [.declined, .missed])
    #expect(listed.map(\.startedAt) == [declinedAt, missedAt])
    #expect(listed.map(\.hasVideo) == [false, true])
  }

  @Test func answeringDuringAnotherCallAsksBeforeItReplaces() async {
    let store = MemoryStore()
    let center = CallCenter(history: store, now: { Date(timeIntervalSince1970: 20) })
    let system = FakeSystem()
    let current = RoomCallViewModel(
      roomId: "!r", repository: FakeCalls(), system: system, center: center)
    await current.load()
    await current.open(title: "Room")
    center.pendingJoinRoomId = "!other"
    let incoming = FakeCalls()
    let answered = RoomCallViewModel(
      roomId: "!other", repository: incoming, system: system, center: center)
    await answered.load()
    await answered.joinIfAnswered(title: "Other")
    #expect(answered.replaceCallPrompt == "End the current call?")
    #expect(center.roomId == "!r")
    #expect(center.pendingJoinRoomId == nil)
    #expect(store.records().isEmpty)
    #expect(await incoming.opened.isEmpty)
    await answered.confirmReplace()
    #expect(center.roomId == "!other")
    #expect(await incoming.opened == [.join])
    #expect(system.started == ["!r", "!other"])
    #expect(store.records().map(\.roomId) == ["!r"])
  }

  @Test func aFailedAnswerStoresNoCall() async {
    let store = MemoryStore()
    let center = CallCenter(history: store, now: { Date(timeIntervalSince1970: 30) })
    center.pendingJoinRoomId = "!r"
    let calls = FakeCalls(failure: .failed)
    let room = RoomCallViewModel(roomId: "!r", repository: calls, center: center)
    await room.load()
    await room.joinIfAnswered(title: "Room")
    #expect(await calls.opened == [.join])
    #expect(room.activeCall == nil)
    #expect(room.errorMessage == "The call could not be started. Please try again.")
    #expect(center.call == nil)
    #expect(center.pendingJoinRoomId == nil)
    #expect(store.records().isEmpty)
  }
}
