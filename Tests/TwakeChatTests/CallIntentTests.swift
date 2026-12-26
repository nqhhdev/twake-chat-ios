import AppShared
import Authentication
import AuthenticationTestSupport
import Domain
import DomainTestSupport
import Foundation
import Intents
import RoomTestSupport
import Testing

@testable import Room
@testable import TwakeChat

private struct RoomsOfOne: RoomListRepository {
  let joined: Set<String>

  func start() async throws(RoomListError) -> AsyncStream<[RoomSummary]> { AsyncStream { _ in } }
  func accept(roomId: String) async throws(RoomListError) {}
  func decline(roomId: String) async throws(RoomListError) {}
  func setUnread(_ unread: Bool, roomId: String) async throws(RoomListError) {}
  func setFavourite(_ favourite: Bool, roomId: String) async throws(RoomListError) {}
  func leave(roomId: String) async throws(RoomListError) {}
  func setMuted(_ muted: Bool, roomId: String) async throws(RoomListError) {}
  func stop() async {}
  func stay(roomId: String) async -> RoomStay? { joined.contains(roomId) ? .joined : .invited }
}

private struct Calls: RoomCallRepository {
  let answer: CallAvailability

  func isAvailable() async -> Bool { answer == .available }
  func availability() async -> CallAvailability { answer }
  func passiveAvailability() async -> CallAvailability { answer }
  func runningCallIsVoice(roomId: String) async -> Bool? { nil }
  func runningCallWindow(roomId: String) async -> RunningCallWindow? { nil }
  func participants(roomId: String, userIds: [String]) async -> [CallParticipant] { [] }
  func decline(roomId: String, notificationEventId: String) async {}
  func callStates(roomId: String) async -> AsyncStream<RoomCallState> {
    AsyncStream { $0.finish() }
  }
  func incomingRingSignals(roomId: String, ringEventId: String) async -> IncomingRingWatch {
    IncomingRingWatch(signals: AsyncStream { $0.finish() }) {}
  }
  func open(roomId: String, intent: CallIntent, presentation: CallPresentation)
    async throws(RoomCallError) -> any CallWidgetSession
  {
    throw .unavailable
  }
}

private struct OffscreenRooms: CallDeclining {
  let joined: Bool?

  func decline(roomId: String, eventId: String, accountSlot: String) async {}
  func endedElsewhere(roomId: String, eventId: String, accountSlot: String) async -> Bool { false }
  func isJoined(roomId: String, accountSlot: String) async -> Bool? { joined }
}

private final class Owner: DeviceOwnerCheck, @unchecked Sendable {
  private let passes: Bool

  init(passes: Bool) { self.passes = passes }

  func method() -> DeviceUnlockMethod? { .faceID }
  func authenticate(reason: String) async -> Bool { passes }
}

private final class OtherSession: CallWidgetSession, @unchecked Sendable {
  let url = URL(filePath: "/call")
  let userId = "@bob:b"
  let widgetId: String? = nil
  func messagesToWidget() async -> AsyncStream<String> { AsyncStream { $0.finish() } }
  func receiveFromWidget(_ message: String) async {}
  func end() async {}
}

@MainActor
struct CallIntentTests {
  private let root: URL
  private let registry: AccountRegistry
  private let provider = FakeCallProvider()
  private let reporter: CallKitReporter
  private let center = CallCenter()

  init() {
    root = FileManager.default.temporaryDirectory.appending(
      path: "CallIntentTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    registry = AccountRegistry(containerURL: root)
    reporter = CallKitReporter(provider: provider, clock: TestClock())
  }

  private func cleanUp() {
    try? FileManager.default.removeItem(at: root)
  }

  private func coordinator(
    signedIn: Bool = true, calls: CallAvailability = .available, appLock: AppLock? = nil,
    offscreen: OffscreenRooms? = nil
  ) -> AccountsCoordinator {
    let inbox = SharedInbox(root: root.appending(path: "Inbox", directoryHint: .isDirectory))
    return AccountsCoordinator(
      registry: registry, legacyUserId: "@alice:a", callDeclining: offscreen, inbox: inbox,
      callCenter: center,
      callSystem: reporter, clock: TestClock(),
      temporaryFiles: TemporaryFiles(root: root.appending(path: "Temporary")),
      storedWebData: { [] }, removeWebData: { _ in }, messageTexts: MessageTextCache(),
      makeRoot: { _, _ in
        let repository = FakeAuthenticationRepository()
        if signedIn {
          repository.restoreResult = .success(
            UserSession(
              userId: "@alice:a", deviceId: "DEVICE",
              homeserverURL: URL(string: "https://matrix.example.org")!, accessToken: "token",
              refreshToken: nil))
        }
        return RootCoordinator(
          repository: repository, roomList: RoomsOfOne(joined: ["!room:a"]),
          appLock: appLock, roomCalls: Calls(answer: calls),
          signInConfiguration: SignInConfiguration(
            registrationURL: nil, workplaceHomeserver: nil, defaultHomeserver: nil,
            privacyURL: URL(string: "https://twake.app/policy")!),
          webAuthenticator: ClosedWebAuthenticator(), shares: ShareCenter(inbox: inbox))
      })
  }

  private func addBob(to accounts: AccountsCoordinator) async throws {
    accounts.startAddingAccount()
    let slot = try #require(accounts.addingSlot)
    await accounts.sessionChanged(.signedIn(userId: "@bob:b"), in: slot)
  }

  private func request(
    account: String = "@alice:a", room: String = "!room:a",
    capability: INCallCapability = .videoCall
  ) throws -> CallIntentRequest {
    let handle = try #require(CallHandle(userId: account, roomId: room))
    return try #require(
      CallIntentRequest(intent(values: [handle.value], capability: capability)))
  }

  private func intent(values: [String], capability: INCallCapability = .videoCall)
    -> INStartCallIntent
  {
    INStartCallIntent(
      callRecordFilter: nil, callRecordToCallBack: nil, audioRoute: .unknown,
      destinationType: .normal,
      contacts: values.map {
        INPerson(
          personHandle: INPersonHandle(value: $0, type: .unknown), nameComponents: nil,
          displayName: "Team", image: nil, contactIdentifier: nil, customIdentifier: nil)
      }, callCapability: capability)
  }

  @Test(arguments: [
    [], ["!room:a"], ["+33123456789"], ["twake:@alice:a/!room:a", "twake:@alice:a/!room:a"],
  ])
  func anIntentThatIsNotOneHandleIsIgnored(values: [String]) {
    #expect(CallIntentRequest(intent(values: values)) == nil)
    #expect(CallIntentRequest(nil) == nil)
  }

  @Test(arguments: [
    (INCallCapability.audioCall, true as Bool?), (.videoCall, false), (.unknown, nil),
  ])
  func aKnownRoomIsAskedToCallWithTheKindOfTheIntent(
    capability: INCallCapability, isVoice: Bool?
  ) async throws {
    defer { cleanUp() }
    let accounts = coordinator()

    await accounts.startCall(try request(capability: capability))

    #expect(center.isCallBack(roomId: "!room:a"))
    #expect(center.answeredKind(roomId: "!room:a") == isVoice)
    #expect(accounts.root.push.pendingRoomId == "!room:a")
    #expect(accounts.notice == nil)
  }

  @Test func anotherAccountsCallSwitchesAccountFirst() async throws {
    defer { cleanUp() }
    let accounts = coordinator()
    try await addBob(to: accounts)

    await accounts.startCall(try request())

    #expect(accounts.activeUserId == "@alice:a")
    #expect(center.isCallBack(roomId: "!room:a"))
  }

  @Test(arguments: [("@eve:e", "!room:a"), ("@alice:a", "!stranger:a")])
  func anUnknownAccountOrRoomShowsTheChatListAndCallsNobody(account: String, room: String)
    async throws
  {
    defer { cleanUp() }
    let accounts = coordinator()

    await accounts.startCall(try request(account: account, room: room))

    #expect(center.pendingJoinRoomId == nil)
    #expect(accounts.root.push.pendingRoomId == nil)
    #expect(accounts.root.push.showsChatList)
    #expect(accounts.notice == .callUnavailable)
  }

  @Test(arguments: [(false, CallAvailability.available), (true, .unavailable)])
  func signedOutOrWithoutCallsNothingIsCalled(signedIn: Bool, calls: CallAvailability)
    async throws
  {
    defer { cleanUp() }
    let accounts = coordinator(signedIn: signedIn, calls: calls)

    await accounts.startCall(try request())

    #expect(center.pendingJoinRoomId == nil)
    #expect(accounts.notice == .callUnavailable)
  }

  @Test func withoutNetworkTheCallCannotBeStartedNow() async throws {
    defer { cleanUp() }
    let accounts = coordinator(calls: .unknown)

    await accounts.startCall(try request())

    #expect(center.pendingJoinRoomId == nil)
    #expect(accounts.notice == .callNotNow)
  }

  @Test(arguments: [(false as Bool?, false), (nil, true)])
  func aRefusedCallOfAnotherAccountDoesNotSwitchToIt(joined: Bool?, isForNow: Bool)
    async throws
  {
    defer { cleanUp() }
    let accounts = coordinator(offscreen: OffscreenRooms(joined: joined))
    try await addBob(to: accounts)
    let shown = accounts.root

    await accounts.startCall(try request())

    #expect(accounts.activeUserId == "@bob:b")
    #expect(accounts.root === shown)
    #expect(center.pendingJoinRoomId == nil)
    #expect(accounts.notice == (isForNow ? .callNotNow : .callUnavailable))
  }

  @Test func aCheckFailingAfterTheSwitchSwitchesBack() async throws {
    defer { cleanUp() }
    let accounts = coordinator(calls: .unavailable)
    try await addBob(to: accounts)

    await accounts.startCall(try request())

    #expect(accounts.activeUserId == "@bob:b")
    #expect(accounts.notice == .callUnavailable)
  }

  @Test func turningTheSettingOffDeletesTheDonations() {
    defer { cleanUp() }
    let accounts = coordinator()
    var forgotAll = 0
    accounts.root.shareSuggestions.system.forgetAll = { forgotAll += 1 }

    reporter.listsCallsInRecents = false
    reporter.listsCallsInRecents = true

    #expect(forgotAll == 1)
  }

  @Test(arguments: [true, false])
  func theCallWaitsForTheAppLock(passes: Bool) async throws {
    let suite = "CallIntentTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer {
      defaults.removePersistentDomain(forName: suite)
      cleanUp()
    }
    defaults.set(true, forKey: AppLock.enabledKey)
    let lock = AppLock(check: Owner(passes: passes), defaults: defaults)
    let accounts = coordinator(appLock: lock)

    await accounts.startCall(try request())
    #expect(center.pendingJoinRoomId == nil)

    await lock.unlock()
    await accounts.callBackAfterUnlock?.value

    #expect(center.isCallBack(roomId: "!room:a") == passes)
  }

  @Test(arguments: [true, false])
  func aStartedCallIsDonatedOnlyWhileCallsAreListed(listed: Bool) async {
    defer { cleanUp() }
    let accounts = coordinator()
    reporter.listsCallsInRecents = listed
    var donated: [INInteraction] = []
    accounts.root.shareSuggestions.system.donate = { donated.append($0) }

    await reporter.reportStarted(UUID(), roomId: "!room:a", title: "Team", hasVideo: true)

    #expect(donated.count == (listed ? 1 : 0))
  }

  @Test func aCallToAnotherAccountNeverEndsARunningCall() async throws {
    defer { cleanUp() }
    let accounts = coordinator()
    try await addBob(to: accounts)
    await center.start(
      ActiveCall(session: OtherSession(), title: "Other"), roomId: "!other:b", system: nil)

    await accounts.startCall(try request())

    #expect(center.isInCall(roomId: "!other:b"))
    #expect(center.pendingJoinRoomId == nil)
    #expect(accounts.notice == .callInProgress)
  }
}
