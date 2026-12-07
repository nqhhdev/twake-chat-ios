import AppShared
import AuthenticationTestSupport
import Domain
import Foundation
import Testing

@testable import TwakeChat

@MainActor
struct CallAvailabilityRecordingTests {
  private let homeserver = URL(string: "https://matrix.example.org")!
  private let session = UserSession(
    userId: "@alice:example.org", deviceId: "DEVICE",
    homeserverURL: URL(string: "https://matrix.example.org")!, accessToken: "token",
    refreshToken: nil)

  private actor ScriptedCalls: RoomCallRepository {
    let value: CallAvailability
    init(_ value: CallAvailability) { self.value = value }
    func availability() async -> CallAvailability { value }
    func isAvailable() async -> Bool { await availability() == .available }
    func decline(roomId: String, notificationEventId: String) async {}
    func callStates(roomId: String) async -> AsyncStream<RoomCallState> {
      AsyncStream { $0.finish() }
    }
    func open(roomId: String, intent: CallIntent) async throws(RoomCallError)
      -> any CallWidgetSession
    {
      throw .unavailable
    }
  }

  @Test func startRecordsAKnownAnswerAndKeepsTheStoredOneWhenDiscoveryFails() async throws {
    let suite = "CallAvailabilityRecordingTests-\(UUID().uuidString)"
    defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
    let stored = try #require(AccountCallAvailability(suiteName: suite))
    stored.record(true, for: .legacy)
    let repository = FakeAuthenticationRepository()
    repository.restoreResult = .success(session)
    let root = RootCoordinator(
      repository: repository,
      roomCalls: RecordedRoomCalls(
        base: ScriptedCalls(.unknown), record: { stored.recordKnown($0, for: .legacy) }),
      defaultHomeserver: homeserver)
    await root.start()
    #expect(stored.isAvailable(for: .legacy))

    let turnedOn = FakeAuthenticationRepository()
    turnedOn.restoreResult = .success(session)
    let second = RootCoordinator(
      repository: turnedOn,
      roomCalls: RecordedRoomCalls(
        base: ScriptedCalls(.available),
        record: { stored.recordKnown($0, for: AccountSlot(id: "b")) }),
      defaultHomeserver: homeserver)
    await second.start()
    #expect(stored.isAvailable(for: AccountSlot(id: "b")))
    #expect(stored.isAvailable(for: .legacy))
  }
}
