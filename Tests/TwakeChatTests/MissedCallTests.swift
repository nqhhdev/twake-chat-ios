import AppShared
import Authentication
import AuthenticationTestSupport
import Domain
import DomainTestSupport
import Foundation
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
  private let answer: Bool
  private var checked: [String] = []

  init(_ answer: Bool = true) { self.answer = answer }

  var slots: [String] { lock.withLock { checked } }

  func isMissed(roomId: String, eventId: String, accountSlot: String) async -> Bool {
    lock.withLock { checked.append(accountSlot) }
    return answer
  }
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

  private func coordinator(_ check: ScriptedCheck) -> AccountsCoordinator {
    let inbox = SharedInbox(root: root.appending(path: "Inbox", directoryHint: .isDirectory))
    return AccountsCoordinator(
      registry: registry, legacyUserId: "@alice:a", inbox: inbox, missedCalls: check,
      notifications: notifications, callCenter: center, callSystem: reporter, clock: TestClock(),
      temporaryFiles: TemporaryFiles(root: root.appending(path: "Temporary")),
      storedWebData: { [] }, removeWebData: { _ in }, messageTexts: MessageTextCache(),
      makeRoot: { _, _ in
        RootCoordinator(
          repository: FakeAuthenticationRepository(),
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
    let accounts = coordinator(ScriptedCheck(false))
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
