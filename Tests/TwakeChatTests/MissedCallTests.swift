import AppShared
import Authentication
import AuthenticationTestSupport
import Domain
import DomainTestSupport
import Foundation
import MatrixData
import RoomTestSupport
import Testing
import UserNotifications

@testable import Room
@testable import TwakeChat

private final class RecordingNotifications: MissedCallNotifications, @unchecked Sendable {
  private let lock = NSLock()
  private var requests: [UNNotificationRequest] = []
  private var shown: [ShownNotification] = []
  private var removed: [String] = []

  var added: [UNNotificationRequest] { lock.withLock { requests } }
  var removedIdentifiers: [String] { lock.withLock { removed } }

  func show(_ notification: ShownNotification) { lock.withLock { shown.append(notification) } }

  func add(_ request: UNNotificationRequest) async throws {
    lock.withLock { requests.append(request) }
  }

  func delivered() async -> [ShownNotification] { lock.withLock { shown } }

  func remove(identifiers: [String]) async { lock.withLock { removed += identifiers } }
}

private final class ScriptedCheck: MissedCallChecking, @unchecked Sendable {
  private let lock = NSLock()
  private let start: Date?
  private var checked: [String] = []

  init(_ start: Date? = Date().addingTimeInterval(-30)) { self.start = start }

  var slots: [String] { lock.withLock { checked } }

  func missedRingStart(roomId: String, eventId: String, accountSlot: String) async -> Date? {
    lock.withLock { checked.append(accountSlot) }
    return start
  }
}

private final class OwnerCheck: DeviceOwnerCheck, @unchecked Sendable {
  private let passes: Bool

  init(passes: Bool) { self.passes = passes }

  func method() -> DeviceUnlockMethod? { .faceID }
  func authenticate(reason: String) async -> Bool { passes }
}

private final class SilentSession: CallWidgetSession, @unchecked Sendable {
  let url = URL(filePath: "/call")
  let userId = "@bob:b"
  let widgetId: String? = nil
  func messagesToWidget() async -> AsyncStream<String> { AsyncStream { $0.finish() } }
  func receiveFromWidget(_ message: String) async {}
  func end() async {}
}

private final class MissedHistory: CallHistoryStoring, @unchecked Sendable {
  private let lock = NSLock()
  private var stored: [CallHistoryRecord] = []

  func records() -> [CallHistoryRecord] { lock.withLock { stored } }

  func remember(_ record: CallHistoryRecord) {
    lock.withLock { stored = CallHistoryList.remembering(stored, record) }
  }
}

@MainActor
struct MissedCallTests {
  private let root: URL
  private let registry: AccountRegistry
  private let notifications = RecordingNotifications()
  private let history = MissedHistory()
  private let provider = FakeCallProvider()
  private let reporter: CallKitReporter
  private let center: CallCenter

  init() {
    root = FileManager.default.temporaryDirectory.appending(
      path: "MissedCallTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    registry = AccountRegistry(containerURL: root)
    reporter = CallKitReporter(provider: provider, clock: TestClock())
    center = CallCenter(history: history)
  }

  private func cleanUp() {
    try? FileManager.default.removeItem(at: root)
  }

  private func coordinator(
    _ check: ScriptedCheck, appLock: AppLock? = nil, widgets: Widgets? = nil
  )
    -> AccountsCoordinator
  {
    let inbox = SharedInbox(root: root.appending(path: "Inbox", directoryHint: .isDirectory))
    return AccountsCoordinator(
      registry: registry, legacyUserId: "@alice:a", inbox: inbox, missedCalls: check,
      notifications: notifications, callCenter: center, callSystem: reporter, clock: TestClock(),
      temporaryFiles: TemporaryFiles(root: root.appending(path: "Temporary")),
      storedWebData: { [] }, removeWebData: { _ in }, messageTexts: MessageTextCache(),
      widgets: widgets,
      makeRoot: { _, _ in
        RootCoordinator(
          repository: FakeAuthenticationRepository(), appLock: appLock,
          signInConfiguration: SignInConfiguration(
            registrationURL: nil, workplaceHomeserver: nil, defaultHomeserver: nil,
            privacyURL: URL(string: "https://twake.app/policy")!),
          webAuthenticator: ClosedWebAuthenticator(), shares: ShareCenter(inbox: inbox))
      })
  }

  private func ring(
    account: String = "@alice:a", isVoice: Bool = false, endsIn: TimeInterval = 60
  ) -> CallRing {
    CallRing(
      roomId: "!room:a", eventId: "$ring", roomName: "Team", isVoice: isVoice,
      expiresAt: Date().addingTimeInterval(endsIn), accountUserId: account)
  }

  @Test func aWidgetLinkOpensItsRoomOnlyForAnAccountOfThisDevice() async {
    defer { cleanUp() }
    let accounts = coordinator(ScriptedCheck())

    await accounts.open(WidgetLink(userId: "@stranger:a", roomId: "!room:a"))
    #expect(accounts.root.links.opening == nil)

    await accounts.open(WidgetLink(userId: "@alice:a", roomId: "!room:a"))
    #expect(accounts.root.links.opening?.roomId == "!room:a")
  }

  @Test(arguments: [
    SessionChange.signedOut(userId: "@alice:a"), .storeCleared(failed: false),
  ])
  func signOutAndClearCacheRemoveTheRoomsFromTheWidget(change: SessionChange) async throws {
    defer { cleanUp() }
    let store = WidgetSnapshotStore(containerURL: root)
    let account = WidgetSnapshot.Account(
      slot: AccountSlot.legacy.id, userId: "@alice:a", unreadTotal: 3,
      rooms: [WidgetSnapshot.Room(id: "!room:a", name: "Secret room", unread: 3)])
    try store.save(try #require(WidgetSnapshot(accounts: [account]).encoded()))
    let registry = registry
    let widgets = Widgets(
      setting: WidgetPreviewSetting(suiteName: "widgets-283-\(UUID().uuidString)"),
      writer: WidgetSnapshotWriter(
        store: store,
        environment: WidgetEnvironment(
          accounts: { registry.load() }, appLockIsOn: { false }, showsPreviews: { false },
          count: { _ in nil }, reload: {}),
        clock: ContinuousClock()),
      registry: registry, background: SystemBackgroundAssertions())
    let accounts = coordinator(ScriptedCheck(), widgets: widgets)

    await accounts.sessionChanged(change, in: .legacy)

    let data = store.data() ?? Data()
    #expect(!String(decoding: data, as: UTF8.self).contains("Secret room"))
  }

  @Test func anExpiredRingLeavesOneMissedCall() async throws {
    defer { cleanUp() }
    let accounts = coordinator(ScriptedCheck())
    _ = await reporter.reportIncoming(ring(endsIn: -10))
    await accounts.missedCallPost?.value

    let request = try #require(notifications.added.first)
    #expect(notifications.added.count == 1)
    #expect(request.identifier == "missed-call.$ring")
    #expect(request.content.title == "Team")
    #expect(request.content.body == String(localized: "Missed video call"))
    #expect(request.content.threadIdentifier == "!room:a")
    #expect(request.content.categoryIdentifier == MissedCall.category)
    #expect(PushPayload.roomId(in: request.content.userInfo) == "!room:a")
    #expect(PushPayload.userId(in: request.content.userInfo) == "@alice:a")
    #expect(request.content.badge == nil)
  }

  @Test func aCallerHangingUpOnAVoiceRingLeavesAMissedVoiceCall() async throws {
    defer { cleanUp() }
    let accounts = coordinator(ScriptedCheck())
    _ = await reporter.reportIncoming(ring(isVoice: true))
    reporter.endIncoming(eventId: "$ring", as: .remoteEnded)
    await accounts.missedCallPost?.value

    #expect(
      notifications.added.map(\.content.body) == [String(localized: "Missed voice call")])
  }

  @Test func theRingReachingTheAppTwiceGivesOneNotification() async {
    defer { cleanUp() }
    let accounts = coordinator(ScriptedCheck())
    _ = await reporter.reportIncoming(ring(endsIn: -10))
    _ = await reporter.reportIncoming(ring(endsIn: -10))
    await accounts.missedCallPost?.value

    #expect(notifications.added.count == 1)
  }

  @Test func aRingAlreadyRecordedAsMissedIsNotNotifiedAgain() async {
    defer { cleanUp() }
    let accounts = coordinator(ScriptedCheck())
    center.noteRing(ring(), outcome: .missed)
    _ = await reporter.reportIncoming(ring(endsIn: -10))
    await accounts.missedCallPost?.value

    #expect(notifications.added.isEmpty)
  }

  @Test(arguments: [CallRingEnd.answeredElsewhere, .declinedElsewhere, .failed])
  func aRingThatEndedForAnotherReasonIsNotMissed(reason: CallRingEnd) async {
    defer { cleanUp() }
    let accounts = coordinator(ScriptedCheck())
    _ = await reporter.reportIncoming(ring())
    reporter.endIncoming(eventId: "$ring", as: reason)
    await accounts.missedCallPost?.value

    #expect(accounts.missedCallPost == nil)
    #expect(notifications.added.isEmpty)
  }

  @Test(arguments: [false, true])
  func aRingAnsweredOrDeclinedHereIsNotMissed(answered: Bool) async throws {
    defer { cleanUp() }
    let accounts = coordinator(ScriptedCheck())
    _ = await reporter.reportIncoming(ring())
    let id = try #require(provider.incomingIds.first)
    if answered { provider.answer(id) } else { provider.end(id) }

    #expect(accounts.missedCallPost == nil)
  }

  @Test func theServerSayingNoLeavesNothing() async {
    defer { cleanUp() }
    let accounts = coordinator(ScriptedCheck(nil))
    _ = await reporter.reportIncoming(ring(endsIn: -10))
    await accounts.missedCallPost?.value

    #expect(notifications.added.isEmpty)
  }

  @Test func aSecondAccountsMissedCallCarriesItsAccount() async throws {
    defer { cleanUp() }
    let check = ScriptedCheck()
    let accounts = coordinator(check)
    accounts.startAddingAccount()
    let slot = try #require(accounts.addingSlot)
    await accounts.sessionChanged(.signedIn(userId: "@bob:b"), in: slot)
    _ = await reporter.reportIncoming(ring(account: "@alice:a", endsIn: -10))
    await accounts.missedCallPost?.value

    let request = try #require(notifications.added.first)
    #expect(check.slots == [AccountSlot.legacy.id])
    #expect(request.content.subtitle == "@alice:a")
    #expect(PushPayload.userId(in: request.content.userInfo) == "@alice:a")
  }

  @Test func signingOutRemovesTheAccountsNotifications() async {
    defer { cleanUp() }
    let accounts = coordinator(ScriptedCheck())
    notifications.show(
      ShownNotification(
        identifier: "missed-call.$ring", roomId: "!room:a", eventId: "$ring", userId: "@alice:a"))
    await accounts.sessionChanged(.signedOut(userId: "@alice:a"), in: .legacy)

    #expect(notifications.removedIdentifiers == ["missed-call.$ring"])
  }

  @Test func callBackSwitchesAccountAndAsksTheRoomToStartACall() async throws {
    defer { cleanUp() }
    let accounts = coordinator(ScriptedCheck())
    accounts.startAddingAccount()
    let slot = try #require(accounts.addingSlot)
    await accounts.sessionChanged(.signedIn(userId: "@bob:b"), in: slot)
    let request = MissedCall.request(ring(), userId: "@alice:a", accountLabel: nil)
    let action = try #require(
      NotificationAction(
        actionIdentifier: MissedCall.callBackAction, userText: nil,
        userInfo: request.content.userInfo, title: request.content.title))
    await accounts.handle(action)

    #expect(accounts.activeUserId == "@alice:a")
    #expect(accounts.root.push.pendingRoomId == "!room:a")
    #expect(center.pendingJoinRoomId == "!room:a")
    #expect(center.isCallBack(roomId: "!room:a"))
    #expect(center.answeredKind(roomId: "!room:a") == false)
  }

  @Test func callBackOfAMissedVoiceCallAsksForAVoiceCall() async throws {
    defer { cleanUp() }
    let accounts = coordinator(ScriptedCheck())
    accounts.startAddingAccount()
    let slot = try #require(accounts.addingSlot)
    await accounts.sessionChanged(.signedIn(userId: "@bob:b"), in: slot)
    let request = MissedCall.request(ring(isVoice: true), userId: "@alice:a", accountLabel: nil)
    let action = try #require(
      NotificationAction(
        actionIdentifier: MissedCall.callBackAction, userText: nil,
        userInfo: request.content.userInfo, title: request.content.title))
    await accounts.handle(action)

    #expect(center.answeredKind(roomId: "!room:a") == true)
  }

  @Test(arguments: [(false, true, false), (true, true, true), (false, false, nil)])
  func callBackKeepsTheKindOfTheMissedCall(isVoice: Bool, isKindKnown: Bool, expected: Bool?)
    throws
  {
    defer { cleanUp() }
    let missed = CallRing(
      roomId: "!room:a", eventId: "$ring", roomName: "Team", isVoice: isVoice,
      expiresAt: Date(), accountUserId: "@alice:a", isKindKnown: isKindKnown)
    let request = MissedCall.request(missed, userId: "@alice:a", accountLabel: nil)
    let action = try #require(
      NotificationAction(
        actionIdentifier: MissedCall.callBackAction, userText: nil,
        userInfo: request.content.userInfo, title: request.content.title))
    #expect(action.isVoice == expected)
    #expect(action.ring == nil)
  }

  private func callBackAction() throws -> NotificationAction {
    let request = MissedCall.request(ring(), userId: "@alice:a", accountLabel: nil)
    return try #require(
      NotificationAction(
        actionIdentifier: MissedCall.callBackAction, userText: nil,
        userInfo: request.content.userInfo, title: request.content.title))
  }

  @Test(arguments: [(-20.0, false), (-40.0, true)])
  func aCallThatEndedBeforeTheRingBeganHidesNothing(endedAt: TimeInterval, missed: Bool) async {
    defer { cleanUp() }
    let accounts = coordinator(ScriptedCheck(Date().addingTimeInterval(-30)))
    let ended = Date().addingTimeInterval(endedAt)
    history.remember(
      CallHistoryRecord(
        id: UUID(), roomId: "!room:a", title: "Team", startedAt: ended, endedAt: ended,
        outcome: .outgoing, hasVideo: true))
    _ = await reporter.reportIncoming(ring(endsIn: -10))
    await accounts.missedCallPost?.value

    #expect(notifications.added.count == (missed ? 1 : 0))
  }

  @Test func aRoomBeingJoinedHasNoMissedCall() async {
    defer { cleanUp() }
    let accounts = coordinator(ScriptedCheck())
    center.pendingJoinRoomId = "!room:a"
    _ = await reporter.reportIncoming(ring(endsIn: -10))
    await accounts.missedCallPost?.value

    #expect(notifications.added.isEmpty)
  }

  @Test(arguments: [true, false])
  func callBackWaitsForTheAppLock(passes: Bool) async throws {
    let suite = "MissedCallTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer {
      defaults.removePersistentDomain(forName: suite)
      cleanUp()
    }
    defaults.set(true, forKey: AppLock.enabledKey)
    let lock = AppLock(check: OwnerCheck(passes: passes), defaults: defaults)
    let accounts = coordinator(ScriptedCheck(), appLock: lock)
    try await accounts.handle(callBackAction())
    #expect(center.pendingJoinRoomId == nil)

    await lock.unlock()
    await accounts.callBackAfterUnlock?.value

    #expect(center.isCallBack(roomId: "!room:a") == passes)
    if !passes {
      lock.phaseChanged(to: .background)
      #expect(center.pendingJoinRoomId == nil)
    }
  }

  @Test func callBackToAnotherAccountNeverEndsARunningCall() async throws {
    defer { cleanUp() }
    let accounts = coordinator(ScriptedCheck())
    accounts.startAddingAccount()
    let slot = try #require(accounts.addingSlot)
    await accounts.sessionChanged(.signedIn(userId: "@bob:b"), in: slot)
    await center.start(
      ActiveCall(session: SilentSession(), title: "Other"), roomId: "!other:b", system: nil)

    try await accounts.handle(callBackAction())

    #expect(accounts.activeUserId == "@bob:b")
    #expect(center.isInCall(roomId: "!other:b"))
    #expect(center.pendingJoinRoomId == nil)
    #expect(accounts.notice == .callInProgress)
  }

  @Test func anAnswerReplacesAPendingCallBack() async throws {
    defer { cleanUp() }
    let accounts = coordinator(ScriptedCheck())
    try await accounts.handle(callBackAction())

    await accounts.answer(ring())

    #expect(center.pendingJoinRoomId == "!room:a")
    #expect(!center.isCallBack(roomId: "!room:a"))
  }

  @Test(arguments: [MissedCall.messageAction, UNNotificationDefaultActionIdentifier])
  func messageAndATapOpenTheRoomWithoutACall(identifier: String) async throws {
    defer { cleanUp() }
    let accounts = coordinator(ScriptedCheck())
    let request = MissedCall.request(ring(), userId: "@alice:a", accountLabel: nil)
    let action = try #require(
      NotificationAction(
        actionIdentifier: identifier, userText: nil, userInfo: request.content.userInfo,
        title: request.content.title))
    await accounts.handle(action)

    #expect(accounts.root.push.pendingRoomId == "!room:a")
    #expect(center.pendingJoinRoomId == nil)
  }

  @Test func hiddenPreviewsShowNeitherTheNameNorTheRoom() {
    let category = MissedCall.notificationCategory
    #expect(!category.options.contains(.hiddenPreviewsShowTitle))
    #expect(!category.options.contains(.hiddenPreviewsShowSubtitle))
    #expect(category.hiddenPreviewsBodyPlaceholder == String(localized: "Missed call"))
  }
}
