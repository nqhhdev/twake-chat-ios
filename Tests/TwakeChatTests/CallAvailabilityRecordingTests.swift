import AppShared
import Domain
import Foundation
import Testing

@testable import TwakeChat

@MainActor
struct CallAvailabilityRecordingTests {
  private actor ScriptedCalls: RoomCallRepository {
    let value: CallAvailability
    init(_ value: CallAvailability) { self.value = value }
    func availability() async -> CallAvailability { value }
    func isAvailable() async -> Bool { await availability() == .available }
    func decline(roomId: String, notificationEventId: String) async {}
    func callStates(roomId: String) async -> AsyncStream<RoomCallState> {
      AsyncStream { $0.finish() }
    }
    func passiveAvailability() async -> CallAvailability { await availability() }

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
      throw .unavailable
    }
  }

  @Test(arguments: [CallAvailability.available, .unavailable, .unknown], [true, false])
  func askingTheRoomRecordsOnlyAKnownAnswer(value: CallAvailability, stored: Bool) async throws {
    let suite = "CallAvailabilityRecordingTests-\(UUID().uuidString)"
    defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
    let availability = try #require(AccountCallAvailability(suiteName: suite))
    availability.record(stored, for: .legacy)
    let calls = RecordedRoomCalls(
      base: ScriptedCalls(value), record: { availability.recordKnown($0, for: .legacy) })
    #expect(await calls.isAvailable() == (value == .available))
    #expect(availability.isAvailable(for: .legacy) == (value.knownAvailable ?? stored))
  }
}
