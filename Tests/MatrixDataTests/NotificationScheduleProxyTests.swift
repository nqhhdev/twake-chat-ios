import Domain
import Foundation
import Testing

@testable import MatrixData

struct NotificationScheduleProxyTests {
  private let type = NotificationSchedule.accountDataType
  private let schedule = NotificationSchedule(
    enabled: true, timeZone: "UTC", days: [1], start: 540, end: 1080)

  private func proxy(_ access: FakeAccountDataAccess) -> NotificationScheduleProxy {
    NotificationScheduleProxy(session: { .init(userId: "@a:x.org", access: access) })
  }

  @Test func savingKeepsUnknownFieldsAndReadsBackBeforeTheEcho() async throws {
    let access = FakeAccountDataAccess(pause: .zero)
    access.setServer(type, #"{"future":1}"#)
    let proxy = proxy(access)
    try await proxy.save(schedule, for: "@a:x.org")
    #expect(access.serverJSON(type)?.contains(#""future":1"#) == true)
    #expect(await proxy.schedule(for: "@a:x.org") == schedule)
  }

  @Test func aLaterRemoteChangeReplacesWhatWasSaved() async throws {
    let access = FakeAccountDataAccess(pause: .zero)
    let proxy = proxy(access)
    try await proxy.save(schedule, for: "@a:x.org")
    access.setStore(
      type, #"{"enabled":false,"timezone":"UTC","days":[2],"start":"10:00","end":"11:00"}"#)
    #expect(await proxy.schedule(for: "@a:x.org")?.days == [2])
  }

  @Test func anotherAccountIsNeverReadOrWritten() async {
    let access = FakeAccountDataAccess(pause: .zero)
    let proxy = proxy(access)
    #expect(await proxy.schedule(for: "@b:x.org") == nil)
    await #expect(throws: NotificationScheduleError.notSignedIn) {
      try await proxy.save(schedule, for: "@b:x.org")
    }
    #expect(access.serverJSON(type) == nil)
  }

  @Test func switchingAccountDuringASlowSaveNeverWritesTheOtherAccount() async throws {
    let first = FakeAccountDataAccess(pause: .zero)
    let second = FakeAccountDataAccess(pause: .zero)
    let current = CurrentAccount()
    let slow = SwitchingAccess(first) { current.switchAccount() }
    let proxy = NotificationScheduleProxy(session: {
      current.switched
        ? .init(userId: "@b:x.org", access: second) : .init(userId: "@a:x.org", access: slow)
    })
    try await proxy.save(schedule, for: "@a:x.org")
    #expect(current.switched)
    #expect(first.serverJSON(type) != nil)
    #expect(second.serverJSON(type) == nil)
    #expect(await proxy.schedule(for: "@b:x.org") == nil)
  }
}

private final class CurrentAccount: @unchecked Sendable {
  private let lock = NSLock()
  private var didSwitch = false

  var switched: Bool { lock.withLock { didSwitch } }

  func switchAccount() {
    lock.withLock { didSwitch = true }
  }
}

private struct SwitchingAccess: AccountDataAccess {
  let base: FakeAccountDataAccess
  let onServerRead: @Sendable () -> Void

  init(_ base: FakeAccountDataAccess, onServerRead: @escaping @Sendable () -> Void) {
    self.base = base
    self.onServerRead = onServerRead
  }

  func storedAccountData(eventType: String) async -> String? {
    await base.storedAccountData(eventType: eventType)
  }

  func serverAccountData(eventType: String) async -> AccountDataRead {
    onServerRead()
    return await base.serverAccountData(eventType: eventType)
  }

  func setAccountData(eventType: String, content: String) async throws {
    try await base.setAccountData(eventType: eventType, content: content)
  }
}

struct QuietHoursCapabilityTests {
  @Test(arguments: [
    ("true", true), ("false", false), ("1", false), (#""true""#, false), ("null", false),
  ])
  func onlyExactlyTrueShowsTheSchedule(_ value: String, expected: Bool) {
    let capabilities = ServerCapabilitiesParser.capabilities(
      wellKnown: Data(#"{"app.twake.chat":{"quiet_hours":\#(value)}}"#.utf8), versions: nil,
      serverName: "x.org", homeserver: nil, build: BuildServices())
    #expect(capabilities.twakeChat.quietHoursEnabled == expected)
  }
}
