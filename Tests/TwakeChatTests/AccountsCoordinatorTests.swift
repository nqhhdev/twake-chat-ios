import AppShared
import Authentication
import AuthenticationTestSupport
import ChatList
import DesignSystem
import Domain
import DomainTestSupport
import Foundation
import MatrixData
import RoomTestSupport
import Settings
import Testing
import UIKit
import UserNotifications
import os

@testable import Room
@testable import TwakeChat

private final class ScriptedAvailability: CallAvailabilitySource, @unchecked Sendable {
  let answers: [String: CallAvailability]
  init(_ answers: [String: CallAvailability]) { self.answers = answers }
  func availability(forUserId userId: String) async -> CallAvailability {
    answers[userId] ?? .unknown
  }
}

private final class ScriptedDecliner: CallDeclining, @unchecked Sendable {
  struct Call: Equatable {
    let roomId: String
    let eventId: String
    let accountSlot: String
  }

  private let lock = NSLock()
  private var recorded: [Call] = []
  private var checked: [Call] = []
  private var open: [String] = []
  private var openAssertions: (@Sendable () async -> [String])?
  private var gate: Gate?
  private var elsewhere = false

  var calls: [Call] { lock.withLock { recorded } }
  var checks: [Call] { lock.withLock { checked } }
  var openAssertionsWhenDeclining: [String] { lock.withLock { open } }

  func whileDeclining(_ open: @escaping @Sendable () async -> [String]) {
    lock.withLock { openAssertions = open }
  }

  func holdDeclines(on gate: Gate) { lock.withLock { self.gate = gate } }

  func answerElsewhere() { lock.withLock { elsewhere = true } }

  func decline(roomId: String, eventId: String, accountSlot: String) async {
    let (assertions, gate) = lock.withLock {
      recorded.append(Call(roomId: roomId, eventId: eventId, accountSlot: accountSlot))
      return (openAssertions, self.gate)
    }
    let seen = await assertions?() ?? []
    lock.withLock { open = seen }
    await gate?.wait()
  }

  func endedElsewhere(roomId: String, eventId: String, accountSlot: String) async -> Bool {
    lock.withLock {
      checked.append(Call(roomId: roomId, eventId: eventId, accountSlot: accountSlot))
      return elsewhere
    }
  }
}

private struct FiveUnread: RoomListRepository {
  func start() async throws(RoomListError) -> AsyncStream<[RoomSummary]> {
    AsyncStream {
      $0.yield([
        RoomSummary(
          id: "!a:b", name: "Team", lastMessageText: nil, lastMessageSender: nil, lastActivity: nil,
          unreadCount: 5)
      ])
    }
  }
  func accept(roomId: String) async throws(RoomListError) {}
  func decline(roomId: String) async throws(RoomListError) {}
  func setUnread(_ unread: Bool, roomId: String) async throws(RoomListError) {}
  func setFavourite(_ favourite: Bool, roomId: String) async throws(RoomListError) {}
  func leave(roomId: String) async throws(RoomListError) {}
  func setMuted(_ muted: Bool, roomId: String) async throws(RoomListError) {}
  func stop() async {}
}

@MainActor
struct AccountsCoordinatorTests {
  @MainActor
  private final class Roots {
    var made:
      [(slot: AccountSlot, root: RootCoordinator, repository: FakeAuthenticationRepository)] =
        []
    let inbox: SharedInbox
    var roomCalls: (any RoomCallRepository)?
    var sync: (any SyncLifecycle)?
    var roomList: (any RoomListRepository)?

    init(inbox: SharedInbox) {
      self.inbox = inbox
    }

    func make(_ slot: AccountSlot, _ change: @escaping @Sendable (SessionChange) -> Void)
      -> RootCoordinator
    {
      let repository = FakeAuthenticationRepository()
      let root = RootCoordinator(
        repository: repository, roomList: roomList, sync: sync, roomCalls: roomCalls,
        signInConfiguration: SignInConfiguration(
          registrationURL: nil, workplaceHomeserver: nil, defaultHomeserver: nil,
          privacyURL: URL(string: "https://twake.app/policy")!),
        webAuthenticator: ClosedWebAuthenticator(), shares: ShareCenter(inbox: inbox))
      made.append((slot, root, repository))
      return root
    }
  }

  private let root: URL
  private let registry: AccountRegistry
  private let suite = "AccountsCoordinatorTests-\(UUID().uuidString)"
  private let badges: AccountBadges
  private let inbox: SharedInbox

  init() throws {
    root = FileManager.default.temporaryDirectory.appending(
      path: "AccountsCoordinatorTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    registry = AccountRegistry(containerURL: root)
    badges = try #require(AccountBadges(suiteName: suite))
    inbox = SharedInbox(root: root.appending(path: "Inbox", directoryHint: .isDirectory))
  }

  private func cleanUp() {
    try? FileManager.default.removeItem(at: root)
    UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
  }

  private func silentReporter() -> CallKitReporter {
    CallKitReporter(provider: FakeCallProvider(), clock: TestClock())
  }

  private func twoAccounts(
    _ roots: Roots, center: CallCenter = CallCenter(), badges shown: ShownBadges = ShownBadges()
  ) async throws -> (AccountsCoordinator, AccountSlot) {
    let accounts = coordinator(roots, callCenter: center, shownBadges: shown)
    accounts.startAddingAccount()
    let slot = try #require(accounts.addingSlot)
    await accounts.sessionChanged(.signedIn(userId: "@bob:b"), in: slot)
    return (accounts, slot)
  }

  private final class ShownBadges {
    var counts: [Int] = []
  }

  private final class Removed {
    var identifiers: [UUID] = []
  }

  private func coordinator(
    _ roots: Roots, legacyUserId: String? = "@alice:a", callCenter: CallCenter = CallCenter(),
    removed: Removed = Removed(), callSystem: CallKitReporter? = nil,
    clock: any Clock<Duration> = TestClock(), stored: [UUID] = [],
    messageTexts: MessageTextCache? = nil, images: DecodedImageCache? = nil,
    background: any BackgroundAssertions = RecordingAssertions(),
    calls: AccountCallAvailability? = nil, scrollPlaces: ScrollPlaceStore? = nil,
    callAvailability: (any CallAvailabilitySource)? = nil,
    callDeclining: (any CallDeclining)? = nil, leftovers: LeftoverStoreSweep? = nil,
    stopRemoteNotifications: @escaping @MainActor (PushCenter) -> Void = { _ in },
    recording: LogRecording? = nil, restartLogs: @escaping @MainActor () -> Void = {},
    shownBadges: ShownBadges = ShownBadges()
  ) -> AccountsCoordinator {
    let temporaryFiles = TemporaryFiles(root: root.appending(path: "Temporary"))
    return AccountsCoordinator(
      registry: registry, legacyUserId: legacyUserId, badges: badges, calls: calls,
      scrollPlaces: scrollPlaces, callAvailability: callAvailability, callDeclining: callDeclining,
      inbox: inbox,
      callCenter: callCenter,
      callSystem: callSystem ?? silentReporter(), clock: clock,
      temporaryFiles: temporaryFiles, storedWebData: { stored },
      removeWebData: { removed.identifiers.append($0) },
      messageTexts: messageTexts ?? MessageTextCache(), images: images ?? DecodedImageCache(),
      background: background, leftovers: leftovers, recording: recording, restartLogs: restartLogs,
      stopRemoteNotifications: stopRemoteNotifications,
      setBadge: { shownBadges.counts.append($0) }, makeRoot: roots.make)
  }

  private func leftoverStore(_ slot: AccountSlot) throws -> (LeftoverStoreSweep, URL) {
    let group = try #require(
      Bundle.main.object(forInfoDictionaryKey: "KeychainAccessGroup") as? String)
    let items = InMemoryKeychainItems()
    let store = registry.storeDirectory(for: slot)
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    let sweep = LeftoverStoreSweep(registry: registry) {
      KeychainSessionStore(
        service: "app.twake.ios.chat.tests.accounts", accessGroup: group,
        account: $0.keychainAccount, items: items)
    }
    return (sweep, store)
  }

  @Test
  func aLaunchLeavesStoresAndSharedFilesOutOfBackups() throws {
    defer { cleanUp() }
    let shared = root.appending(path: "Inbox", directoryHint: .isDirectory)
    let store = registry.storeDirectory(for: .legacy)
    for directory in [store, shared] {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    _ = coordinator(Roots(inbox: inbox))

    for directory in [store, shared] {
      let values = try URL(filePath: directory.path(percentEncoded: false))
        .resourceValues(forKeys: [.isExcludedFromBackupKey])
      #expect(values.isExcludedFromBackup == true)
    }
  }

  @Test
  func aLaunchSweepsALeftOverSignOutStore() throws {
    defer { cleanUp() }
    let left = FileManager.default.temporaryDirectory.appending(
      path: "twake-chat-sign-out-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)

    _ = coordinator(Roots(inbox: inbox))

    #expect(!FileManager.default.fileExists(atPath: left.path(percentEncoded: false)))
  }

  @Test
  func accountsWithoutTheirStoreAreNamedInOneNotice() async throws {
    defer { cleanUp() }
    let roots = Roots(inbox: inbox)
    let (accounts, slot) = try await twoAccounts(roots)

    await accounts.sessionChanged(.storeMissing(userId: "@bob:b"), in: slot)
    await accounts.sessionChanged(.storeMissing(userId: "@bob:b"), in: slot)
    await accounts.sessionChanged(.storeMissing(userId: "@alice:a"), in: .legacy)

    #expect(accounts.notice == .signInAgain(["@bob:b", "@alice:a"]))
  }

  private func signOutWithoutTheServer(
    _ accounts: AccountsCoordinator, _ roots: Roots, slot: AccountSlot, userId: String
  ) async throws {
    let made = try #require(roots.made.last { $0.root === accounts.root })
    made.repository.restoreResult = .success(
      UserSession(
        userId: userId, deviceId: "DEVICE",
        homeserverURL: URL(string: "https://matrix.example.org")!, accessToken: "token",
        refreshToken: nil))
    made.repository.logoutResult = .failure(.serverNotInformed)
    made.repository.onSignedOut = {
      await accounts.sessionChanged(.signedOut(userId: userId), in: slot)
    }
    let root = accounts.root
    await root.start()
    guard case .signedIn(let signedIn) = root.authentication?.screen else {
      Issue.record("expected the signed-in state")
      return
    }
    await signedIn.logOut()
  }

  @Test func signingOutWithoutTheServerShowsTheNextAccountAndOneNotice() async throws {
    defer { cleanUp() }
    let roots = Roots(inbox: inbox)
    let (accounts, slot) = try await twoAccounts(roots)
    await accounts.switchTo(userId: "@bob:b")

    try await signOutWithoutTheServer(accounts, roots, slot: slot, userId: "@bob:b")

    #expect(accounts.activeUserId == "@alice:a")
    #expect(accounts.list.accounts.map(\.userId) == ["@alice:a"])
    #expect(accounts.notice == .serverNotInformed)
    accounts.dismissNotice()
    #expect(accounts.notice == nil)
  }

  @Test func signingOutTheOnlyAccountWithoutTheServerEndsOnWelcome() async throws {
    defer { cleanUp() }
    let roots = Roots(inbox: inbox)
    let accounts = coordinator(roots)

    try await signOutWithoutTheServer(accounts, roots, slot: .legacy, userId: "@alice:a")

    guard case .welcome = accounts.root.authentication?.screen else {
      Issue.record("expected TwakeWelcome")
      return
    }
    #expect(accounts.list.accounts.isEmpty)
    #expect(accounts.notice == .serverNotInformed)
  }

  private func recordedLogs() throws -> LogRecording {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let recording = LogRecording(containerURL: root)
    recording.start()
    try #require(recording.isOn())
    try Data("line".utf8).write(to: recording.logs.directory.appending(path: "app.log"))
    return recording
  }

  @Test func theSignOutOfTheLastAccountEndsTheRecordingAndDeletesTheLogs() async throws {
    defer { cleanUp() }
    let recording = try recordedLogs()
    let accounts = coordinator(Roots(inbox: inbox), recording: recording)
    accounts.startAddingAccount()
    let slot = try #require(accounts.addingSlot)
    await accounts.sessionChanged(.signedIn(userId: "@bob:b"), in: slot)

    await accounts.sessionChanged(.signedOut(userId: "@bob:b"), in: slot)
    #expect(recording.logs.files().map(\.name) == ["app.log"])
    await accounts.sessionChanged(.signedOut(userId: "@alice:a"), in: .legacy)
    #expect(recording.logs.files().isEmpty)
    #expect(!recording.isOn())
  }

  @Test func clearCacheDeletesTheLogsAndKeepsRecording() async throws {
    defer { cleanUp() }
    let recording = try recordedLogs()
    var restarts = 0
    let accounts = coordinator(
      Roots(inbox: inbox), recording: recording, restartLogs: { restarts += 1 })

    await accounts.sessionChanged(.storeCleared(failed: false), in: .legacy)

    #expect(recording.logs.files().isEmpty)
    #expect(recording.isOn())
    #expect(restarts == 1)
  }

  @Test func remoteNotificationsStopOnlyOnceNoAccountIsLeft() async throws {
    defer { cleanUp() }
    let roots = Roots(inbox: inbox)
    var stopped: [PushCenter] = []
    let accounts = coordinator(roots, stopRemoteNotifications: { stopped.append($0) })
    accounts.startAddingAccount()
    let slot = try #require(accounts.addingSlot)
    await accounts.sessionChanged(.signedIn(userId: "@bob:b"), in: slot)

    await accounts.sessionChanged(.signedOut(userId: "@bob:b"), in: slot)
    #expect(stopped.isEmpty)
    await accounts.sessionChanged(.signedOut(userId: "@alice:a"), in: .legacy)
    #expect(stopped.count == 1)
    #expect(stopped.first === accounts.root.push)
  }

  @Test(arguments: [
    AccountsCoordinator.Notice.callInProgress, .cacheNotCleared, .full,
  ])
  func aLaterNoticeDoesNotLoseTheServerNotice(later: AccountsCoordinator.Notice) async throws {
    defer { cleanUp() }
    let roots = Roots(inbox: inbox)
    let accounts = coordinator(roots)
    try #require(roots.made.first).root.onServerNotInformed()

    accounts.notice = later
    accounts.dismissNotice()

    await waitUntil { accounts.notice != nil }
    #expect(accounts.notice == .serverNotInformed)
  }

  @Test(arguments: [true, false])
  func theServerNoticeAndTheMissingStoreNoticeFollowEachOther(isStoreFirst: Bool) async throws {
    defer { cleanUp() }
    let roots = Roots(inbox: inbox)
    let (accounts, slot) = try await twoAccounts(roots)
    let tellNoServer = try #require(roots.made.first).root.onServerNotInformed

    if isStoreFirst {
      await accounts.sessionChanged(.storeMissing(userId: "@bob:b"), in: slot)
      tellNoServer()
    } else {
      tellNoServer()
      await accounts.sessionChanged(.storeMissing(userId: "@bob:b"), in: slot)
    }

    #expect(accounts.notice == .signInAgain(["@bob:b"]))
    accounts.dismissNotice()
    await waitUntil { accounts.notice != nil }
    #expect(accounts.notice == .serverNotInformed)
    accounts.dismissNotice()
    #expect(accounts.notice == nil)
  }

  @Test(arguments: [true, false])
  func aLaunchRemovesALeftoverStoreOnlyWhenTheListWasRead(hasList: Bool) async throws {
    defer { cleanUp() }
    if hasList { try registry.save(AccountList()) }
    let (leftovers, store) = try leftoverStore(.fresh())

    let accounts = coordinator(Roots(inbox: inbox), leftovers: leftovers)
    await accounts.leftoverSweep?.value

    #expect(FileManager.default.fileExists(atPath: store.path(percentEncoded: false)) == !hasList)
  }

  @Test
  func anAccountBeingAddedAtLaunchKeepsTheFirstSlot() async throws {
    defer { cleanUp() }
    let slot = AccountSlot.fresh()
    try registry.save(AccountList(accounts: [AccountRecord(userId: "@bob:b", slot: slot)]))
    let (leftovers, store) = try leftoverStore(.legacy)

    let accounts = coordinator(Roots(inbox: inbox), legacyUserId: nil, leftovers: leftovers)
    accounts.startAddingAccount()
    await accounts.leftoverSweep?.value

    #expect(accounts.addingSlot == .legacy)
    #expect(FileManager.default.fileExists(atPath: store.path(percentEncoded: false)))
  }

  enum WayOut: CaseIterable {
    case settingsLogOut, chatListLogOut, accountDeleted, sessionExpired, failedRestore
  }

  private struct SilentRoomList: RoomListRepository {
    func start() async throws(RoomListError) -> AsyncStream<[RoomSummary]> {
      AsyncStream { _ in }
    }
    func accept(roomId: String) async throws(RoomListError) {}
    func decline(roomId: String) async throws(RoomListError) {}
    func setUnread(_ unread: Bool, roomId: String) async throws(RoomListError) {}
    func setFavourite(_ favourite: Bool, roomId: String) async throws(RoomListError) {}
    func leave(roomId: String) async throws(RoomListError) {}
    func setMuted(_ muted: Bool, roomId: String) async throws(RoomListError) {}
    func stop() async {}
  }

  @Test(arguments: WayOut.allCases)
  func everySessionEndForgetsTheMessageTexts(wayOut: WayOut) async throws {
    defer { cleanUp() }
    let texts = MessageTextCache()
    let images = DecodedImageCache()
    let picture = UIImage()
    let repository = FakeAuthenticationRepository()
    repository.restoreResult =
      wayOut == .failedRestore
      ? .failure(.unknown)
      : .success(
        UserSession(
          userId: "@alice:a", deviceId: "DEVICE",
          homeserverURL: URL(string: "https://matrix.example.org")!, accessToken: "token",
          refreshToken: nil))
    let accounts = AccountsCoordinator(
      registry: registry, legacyUserId: "@alice:a", badges: badges, inbox: inbox,
      callCenter: CallCenter(), callSystem: silentReporter(),
      temporaryFiles: TemporaryFiles(root: root.appending(path: "Temporary")),
      storedWebData: { [] }, removeWebData: { _ in }, messageTexts: texts,
      images: images,
      makeRoot: { _, _ in
        RootCoordinator(
          repository: repository, roomList: SilentRoomList(), defaultHomeserver: nil)
      })
    repository.onSignedOut = {
      await accounts.sessionChanged(.signedOut(userId: "@alice:a"), in: .legacy)
    }
    let coordinator = accounts.root
    await coordinator.start()
    _ = texts.text(for: "a decrypted secret")
    #expect(texts.cachedText(for: "a decrypted secret") != nil)
    images.store(picture, source: "a decrypted picture", pixels: 96)
    #expect(images.image(source: "a decrypted picture", pixels: 96) != nil)

    switch wayOut {
    case .settingsLogOut, .chatListLogOut:
      guard case .signedIn(let signedIn) = coordinator.authentication?.screen else {
        Issue.record("expected the signed-in state")
        return
      }
      if wayOut == .settingsLogOut {
        await coordinator.settings(for: signedIn).logOut()
      } else {
        await coordinator.chatList(for: signedIn)?.logOut()
      }
    case .accountDeleted: await coordinator.accountDeleted()
    case .sessionExpired:
      repository.restoreResult = .success(nil)
      await coordinator.sessionExpired()
    case .failedRestore: await coordinator.logOutAfterFailedRestore()
    }

    #expect(repository.logoutCallCount == 1)
    #expect(texts.cachedText(for: "a decrypted secret") == nil)
    _ = texts.text(for: "a row still on screen")
    #expect(texts.cachedText(for: "a row still on screen") == nil)
    #expect(images.image(source: "a decrypted picture", pixels: 96) == nil)
    images.store(picture, source: "a load still running", pixels: 96)
    #expect(images.image(source: "a load still running", pixels: 96) == nil)

    await accounts.sessionChanged(.signedIn(userId: "@alice:a"), in: .legacy)
    _ = texts.text(for: "the next session")
    #expect(texts.cachedText(for: "the next session") != nil)
    images.store(picture, source: "the next session", pixels: 96)
    #expect(images.image(source: "the next session", pixels: 96) != nil)
  }

  private struct OneRoomList: RoomListRepository {
    func start() async throws(RoomListError) -> AsyncStream<[RoomSummary]> {
      AsyncStream {
        $0.yield([
          RoomSummary(
            id: "!a:x", name: "a", lastMessageText: nil, lastMessageSender: nil,
            lastActivity: nil)
        ])
      }
    }
    func accept(roomId: String) async throws(RoomListError) {}
    func decline(roomId: String) async throws(RoomListError) {}
    func setUnread(_ unread: Bool, roomId: String) async throws(RoomListError) {}
    func setFavourite(_ favourite: Bool, roomId: String) async throws(RoomListError) {}
    func leave(roomId: String) async throws(RoomListError) {}
    func setMuted(_ muted: Bool, roomId: String) async throws(RoomListError) {}
    func stop() async {}
  }

  private struct OneReaction: ActivityReactionsRepository {
    func reactions(inRooms roomIds: [String]) async -> [String: [ActivityReaction]] {
      [
        "!a:x": [
          ActivityReaction(
            roomId: "!a:x", roomName: "a", eventId: "$1", key: "👍", senderId: "@b:b",
            senderName: "Bob", reactedAt: .now, messageText: "a decrypted secret")
        ]
      ]
    }
  }

  enum ActivityExit: CaseIterable {
    case settingsLogOut, chatListLogOut, accountDeleted, sessionExpired, accountSwitch
  }

  @Test(arguments: ActivityExit.allCases)
  func everySessionEndEmptiesTheActivity(exit: ActivityExit) async throws {
    defer { cleanUp() }
    let repository = FakeAuthenticationRepository()
    repository.restoreResult = .success(
      UserSession(
        userId: "@alice:a", deviceId: "DEVICE",
        homeserverURL: URL(string: "https://matrix.example.org")!, accessToken: "token",
        refreshToken: nil))
    let accounts = AccountsCoordinator(
      registry: registry, legacyUserId: "@alice:a", badges: badges, inbox: inbox,
      callCenter: CallCenter(), callSystem: silentReporter(),
      temporaryFiles: TemporaryFiles(root: root.appending(path: "Temporary")),
      storedWebData: { [] }, removeWebData: { _ in }, messageTexts: MessageTextCache(),
      makeRoot: { _, _ in
        RootCoordinator(
          repository: repository, roomList: OneRoomList(), activityReactions: OneReaction(),
          signInConfiguration: SignInConfiguration(
            registrationURL: nil, workplaceHomeserver: nil, defaultHomeserver: nil,
            privacyURL: URL(string: "https://twake.app/policy")!),
          webAuthenticator: ClosedWebAuthenticator())
      })
    repository.onSignedOut = {
      await accounts.sessionChanged(.signedOut(userId: "@alice:a"), in: .legacy)
    }
    let coordinator = accounts.root
    await coordinator.start()
    guard case .signedIn(let signedIn) = coordinator.authentication?.screen else {
      Issue.record("expected the signed-in state")
      return
    }
    let chatList = try #require(coordinator.chatList(for: signedIn))
    let running = Task { await chatList.start() }
    defer { running.cancel() }
    await waitUntil { !chatList.allJoinedRooms.isEmpty }
    await chatList.refreshActivity()
    #expect(!chatList.reactions.isEmpty)

    switch exit {
    case .settingsLogOut: await coordinator.settings(for: signedIn).logOut()
    case .chatListLogOut: await chatList.logOut()
    case .accountDeleted: await coordinator.accountDeleted()
    case .sessionExpired:
      repository.restoreResult = .success(nil)
      await coordinator.sessionExpired()
    case .accountSwitch:
      accounts.startAddingAccount()
      let slot = try #require(accounts.addingSlot)
      await accounts.sessionChanged(.signedIn(userId: "@bob:b"), in: slot)
    }

    #expect(chatList.reactions.isEmpty)
  }

  @Test func switchingAccountForgetsTheMessageTexts() async throws {
    defer { cleanUp() }
    let texts = MessageTextCache()
    let images = DecodedImageCache()
    let accounts = coordinator(Roots(inbox: inbox), messageTexts: texts, images: images)
    accounts.startAddingAccount()
    let slot = try #require(accounts.addingSlot)
    await accounts.sessionChanged(.signedIn(userId: "@bob:b"), in: slot)
    _ = texts.text(for: "bob's secret")
    images.store(UIImage(), source: "bob's picture", pixels: 96)

    await accounts.switchTo(userId: "@alice:a")

    #expect(accounts.rootSlot == .legacy)
    #expect(texts.cachedText(for: "bob's secret") == nil)
    #expect(images.image(source: "bob's picture", pixels: 96) == nil)
    _ = texts.text(for: "alice's text")
    #expect(texts.cachedText(for: "alice's text") != nil)
  }

  private final class SilentSession: CallWidgetSession {
    let url = URL(string: "https://call.example.org/room")!
    let userId = "@alice:a"
    let widgetId: String? = nil
    func messagesToWidget() async -> AsyncStream<String> { AsyncStream { $0.finish() } }
    func receiveFromWidget(_ message: String) async {}
    func end() async {}
  }

  @Test(arguments: [nil, URL(string: "https://meet.example.org")])
  func signingOutTheOnlyAccountEndsItsCallAndRemovesItsWebData(meetBase: URL?) async throws {
    defer { cleanUp() }
    let center = CallCenter()
    let removed = Removed()
    let accounts = coordinator(Roots(inbox: inbox), callCenter: center, removed: removed)
    await center.start(
      ActiveCall(session: SilentSession(), title: "Team", meetBase: meetBase),
      roomId: "!room:a", system: nil)
    await accounts.sessionChanged(.signedOut(userId: "@alice:a"), in: .legacy)
    #expect(center.call == nil)
    await waitUntil { !removed.identifiers.isEmpty }
    #expect(removed.identifiers == [MeetWebData.identifier(userId: "@alice:a")])
  }

  @Test func droppingADuplicateSignInKeepsTheAccountsWebData() async throws {
    defer { cleanUp() }
    let removed = Removed()
    let accounts = coordinator(Roots(inbox: inbox), removed: removed)
    accounts.startAddingAccount()
    let slot = try #require(accounts.addingSlot)
    await accounts.sessionChanged(.signedOut(userId: "@alice:a"), in: slot)
    try await Task.sleep(for: .milliseconds(50))
    #expect(removed.identifiers.isEmpty)
  }

  @Test func theSignedInSingleAccountOpensInItsOwnSlot() {
    defer { cleanUp() }
    let roots = Roots(inbox: inbox)
    let accounts = coordinator(roots)
    #expect(accounts.rootSlot == .legacy)
    #expect(accounts.activeUserId == "@alice:a")
    #expect(registry.load()?.accounts.map(\.userId) == ["@alice:a"])
    #expect(AppDelegate.push === accounts.root.push)
  }

  @Test func aFirstLaunchSignsInInTheLegacySlot() {
    defer { cleanUp() }
    let accounts = coordinator(Roots(inbox: inbox), legacyUserId: nil)
    #expect(accounts.rootSlot == .legacy)
    #expect(accounts.activeUserId == nil)
    #expect(accounts.list.accounts.isEmpty)
  }

  @Test func aSignInInTheRootSlotListsTheAccount() async {
    defer { cleanUp() }
    let accounts = coordinator(Roots(inbox: inbox), legacyUserId: nil)
    await accounts.sessionChanged(.signedIn(userId: "@alice:a"), in: .legacy)
    #expect(accounts.activeUserId == "@alice:a")
    #expect(accounts.adding == nil)
  }

  @Test func anAddedAccountComesOnScreenInAFreshSlot() async throws {
    defer { cleanUp() }
    let roots = Roots(inbox: inbox)
    let accounts = coordinator(roots)
    let first = accounts.root
    accounts.startAddingAccount()
    let slot = try #require(accounts.addingSlot)
    #expect(!slot.isLegacy)
    let adding = try #require(accounts.adding)
    await accounts.sessionChanged(.signedIn(userId: "@bob:b"), in: slot)
    #expect(accounts.root === adding)
    #expect(accounts.root !== first)
    #expect(accounts.rootSlot == slot)
    #expect(accounts.adding == nil)
    #expect(accounts.list.accounts.map(\.userId) == ["@alice:a", "@bob:b"])
    #expect(accounts.activeUserId == "@bob:b")
  }

  @Test func anAccountAlreadyListedIsSignedOutAgainAndNamed() async throws {
    defer { cleanUp() }
    let roots = Roots(inbox: inbox)
    let accounts = coordinator(roots)
    let first = accounts.root
    accounts.startAddingAccount()
    let slot = try #require(accounts.addingSlot)
    await accounts.sessionChanged(.signedIn(userId: "@alice:a"), in: slot)
    #expect(accounts.notice == .alreadyAdded("@alice:a"))
    #expect(accounts.root === first)
    #expect(accounts.adding == nil)
    #expect(roots.made.last?.repository.logoutCallCount == 1)
    await accounts.sessionChanged(.signedOut(userId: "@alice:a"), in: slot)
    #expect(accounts.list.accounts.map(\.userId) == ["@alice:a"])
    #expect(accounts.root === first)
  }

  @Test func noAccountIsAddedPastTheMaximum() async throws {
    defer { cleanUp() }
    let accounts = coordinator(Roots(inbox: inbox))
    for index in 1..<AccountList.maximum {
      accounts.startAddingAccount()
      let slot = try #require(accounts.addingSlot)
      await accounts.sessionChanged(.signedIn(userId: "@u\(index):a"), in: slot)
    }
    #expect(accounts.list.isFull)
    #expect(!accounts.canAddAccount)
    accounts.startAddingAccount()
    #expect(accounts.adding == nil)
  }

  @Test func switchingBuildsTheOtherAccountsRoot() async throws {
    defer { cleanUp() }
    let roots = Roots(inbox: inbox)
    let accounts = coordinator(roots)
    accounts.startAddingAccount()
    let slot = try #require(accounts.addingSlot)
    await accounts.sessionChanged(.signedIn(userId: "@bob:b"), in: slot)
    await accounts.switchTo(userId: "@alice:a")
    #expect(accounts.rootSlot == .legacy)
    #expect(accounts.activeUserId == "@alice:a")
    #expect(registry.load()?.active?.userId == "@alice:a")
    #expect(roots.made.last?.slot == .legacy)
    let count = roots.made.count
    await accounts.switchTo(userId: "@alice:a")
    await accounts.switchTo(userId: "@nobody:a")
    #expect(roots.made.count == count)
  }

  @Test(arguments: [false, true])
  func aClearedCacheRebuildsOnlyTheAccountOnScreen(failed: Bool) async throws {
    defer { cleanUp() }
    let roots = Roots(inbox: inbox)
    let (accounts, slot) = try await twoAccounts(roots)
    let old = accounts.root
    old.unsavedRecoveryKey = "key"
    let listed = accounts.list
    let count = roots.made.count

    await accounts.sessionChanged(.storeCleared(failed: failed), in: slot)

    #expect(accounts.root !== old)
    #expect(accounts.rootSlot == slot)
    #expect(accounts.root.unsavedRecoveryKey == "key")
    #expect(accounts.list == listed)
    #expect(roots.made.count == count + 1)
    #expect(roots.made.last?.slot == slot)
    #expect(accounts.notice == (failed ? .cacheNotCleared : nil))

    await accounts.sessionChanged(.storeCleared(failed: false), in: .legacy)
    #expect(roots.made.count == count + 1)
  }

  @Test func theRebuildAfterClearingKeepsACallAndTheRoomToOpen() async {
    defer { cleanUp() }
    let center = CallCenter()
    let accounts = coordinator(Roots(inbox: inbox), callCenter: center)
    await center.start(
      ActiveCall(session: SilentSession(), title: "Team", meetBase: nil),
      roomId: "!room:a", system: nil)
    let old = accounts.root
    old.push.pendingRoomId = "!room:a"

    await accounts.sessionChanged(.storeCleared(failed: false), in: .legacy)

    #expect(accounts.root !== old)
    #expect(center.call != nil)
    #expect(accounts.root.push.pendingRoomId == "!room:a")
    await center.end()
  }

  @Test func signingOutOfTheAccountOnScreenOpensTheNextOne() async throws {
    defer { cleanUp() }
    let accounts = coordinator(Roots(inbox: inbox))
    accounts.startAddingAccount()
    let slot = try #require(accounts.addingSlot)
    await accounts.sessionChanged(.signedIn(userId: "@bob:b"), in: slot)
    await accounts.sessionChanged(.signedOut(userId: "@bob:b"), in: slot)
    #expect(accounts.rootSlot == .legacy)
    #expect(accounts.activeUserId == "@alice:a")
    #expect(accounts.list.accounts.map(\.userId) == ["@alice:a"])
  }

  @Test func signingOutOfTheLastAccountStaysOnItsSignInScreen() async {
    defer { cleanUp() }
    let accounts = coordinator(Roots(inbox: inbox))
    let only = accounts.root
    await accounts.sessionChanged(.signedOut(userId: "@alice:a"), in: .legacy)
    #expect(accounts.root === only)
    #expect(accounts.list.accounts.isEmpty)
  }

  @Test func cancellingAnAdditionDeletesWhatItsSlotHolds() async throws {
    defer { cleanUp() }
    let accounts = coordinator(Roots(inbox: inbox))
    accounts.startAddingAccount()
    let slot = try #require(accounts.addingSlot)
    let store = registry.storeDirectory(for: slot)
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    await accounts.cancelAddingAccount()
    #expect(accounts.adding == nil)
    #expect(!FileManager.default.fileExists(atPath: store.path(percentEncoded: false)))
    #expect(accounts.list.accounts.map(\.userId) == ["@alice:a"])
  }

  @Test func theNoticesSayWhatHappened() {
    #expect(
      AccountsCoordinator.Notice.alreadyAdded("@a:b").message
        == "@a:b is already signed in on this device.")
    #expect(AccountsCoordinator.Notice.full.message == "You can add up to 5 accounts.")
  }

  @Test func aNotificationOfAnotherAccountSwitchesToItFirst() async throws {
    defer { cleanUp() }
    let (accounts, _) = try await twoAccounts(Roots(inbox: inbox))
    let action = try #require(
      NotificationAction(
        actionIdentifier: UNNotificationDefaultActionIdentifier, userText: nil,
        userInfo: ["room_id": "!r:a", "user_id": "@alice:a"], title: "Team"))
    await accounts.handle(action)
    #expect(accounts.activeUserId == "@alice:a")
    #expect(accounts.root.push.pendingRoomId == "!r:a")
  }

  @Test func aNotificationOfTheAccountOnScreenOrOfNoneStays() async throws {
    defer { cleanUp() }
    let (accounts, slot) = try await twoAccounts(Roots(inbox: inbox))
    let infos: [[AnyHashable: Any]] = [
      ["room_id": "!r:a", "user_id": "@bob:b"], ["room_id": "!r:a"],
      ["room_id": "!r:a", "user_id": "@carol:c"],
    ]
    for info in infos {
      let action = try #require(
        NotificationAction(
          actionIdentifier: UNNotificationDefaultActionIdentifier, userText: nil, userInfo: info,
          title: ""))
      await accounts.handle(action)
      #expect(accounts.rootSlot == slot)
    }
  }

  @Test func aShareFromASuggestionOpensInItsAccount() async throws {
    defer { cleanUp() }
    let (accounts, _) = try await twoAccounts(Roots(inbox: inbox))
    _ = try inbox.begin()
    try inbox.finish(SharedItems(text: "Hi", roomId: "!r:a", accountUserId: "@alice:a"))
    await accounts.openShare()
    #expect(accounts.activeUserId == "@alice:a")
    #expect(accounts.root.shares.suggested?.roomId == "!r:a")
  }

  @Test func aPendingShareFollowsASwitch() async throws {
    defer { cleanUp() }
    let (accounts, _) = try await twoAccounts(Roots(inbox: inbox))
    _ = try inbox.begin()
    try inbox.finish(SharedItems(text: "Hi"))
    await accounts.openShare()
    #expect(accounts.root.shares.pending != nil)
    await accounts.switchTo(userId: "@alice:a")
    #expect(accounts.root.shares.pending?.text == "Hi")
  }

  @Test func signingOutForgetsTheAccountsBadge() async throws {
    defer { cleanUp() }
    let (accounts, slot) = try await twoAccounts(Roots(inbox: inbox))
    badges.record(4, for: slot)
    await accounts.sessionChanged(.signedOut(userId: "@bob:b"), in: slot)
    #expect(badges.count(for: slot) == 0)
  }

  @Test func signingOutTakesTheAccountsCountOffTheIconBadge() async throws {
    defer { cleanUp() }
    let shown = ShownBadges()
    let (accounts, slot) = try await twoAccounts(Roots(inbox: inbox), badges: shown)
    badges.record(2, for: .legacy)
    badges.record(4, for: slot)
    await accounts.sessionChanged(.signedOut(userId: "@bob:b"), in: slot)
    await accounts.sessionChanged(.signedOut(userId: "@alice:a"), in: .legacy)
    #expect(shown.counts == [2, 0])
  }

  @Test func aSignedOutAccountIsNotCountedAgainInTheBackground() async throws {
    defer { cleanUp() }
    let roots = Roots(inbox: inbox)
    roots.roomList = FiveUnread()
    let shown = ShownBadges()
    let accounts = coordinator(roots, shownBadges: shown)
    let made = try #require(roots.made.first)
    made.repository.restoreResult = .success(
      UserSession(
        userId: "@alice:a", deviceId: "DEVICE",
        homeserverURL: try #require(URL(string: "https://a")), accessToken: "token",
        refreshToken: nil))
    await made.root.start()
    guard case .signedIn(let signedIn) = made.root.authentication?.screen else {
      Issue.record("expected the signed-in state")
      return
    }
    let chatList = try #require(made.root.chatList(for: signedIn))
    let listing = Task { await chatList.start() }
    defer { listing.cancel() }
    await waitUntil { made.root.lifecycle.unreadCount() == 5 }
    #expect(made.root.lifecycle.unreadCount() == 5)
    made.root.lifecycle.badgeTotal = { [badges] count in
      badges.record(count, for: .legacy)
      return badges.total(for: AccountList(), including: .legacy)
    }

    await accounts.sessionChanged(.signedOut(userId: "@alice:a"), in: .legacy)
    made.root.lifecycle.phaseChanged(to: .background)

    #expect(badges.recorded(for: .legacy) == nil)
    #expect(shown.counts.last == 0)
  }

  @Test func startingWithNoAccountClearsAnOldIconBadge() async throws {
    defer { cleanUp() }
    let shown = ShownBadges()
    badges.record(22, for: .legacy)
    let accounts = coordinator(Roots(inbox: inbox), legacyUserId: nil, shownBadges: shown)
    await accounts.badgeClear?.value
    #expect(shown.counts == [0])
    #expect(badges.recorded(for: .legacy) == nil)
  }

  @Test func signingOutRemovesOnlyThatAccountsScrollPlaces() async throws {
    defer { cleanUp() }
    let places = try #require(ScrollPlaceStore(suiteName: suite))
    let accounts = coordinator(Roots(inbox: inbox), scrollPlaces: places)
    accounts.startAddingAccount()
    let slot = try #require(accounts.addingSlot)
    await accounts.sessionChanged(.signedIn(userId: "@bob:b"), in: slot)
    places.record(ScrollPlace(roomId: "!a", eventId: "$1"), for: .legacy)
    places.record(ScrollPlace(roomId: "!b", eventId: nil), for: slot)
    await accounts.sessionChanged(.signedOut(userId: "@bob:b"), in: slot)
    #expect(places.places(for: slot).isEmpty)
    #expect(places.places(for: .legacy) == [ScrollPlace(roomId: "!a", eventId: "$1")])
  }

  @Test func theAccountOnScreenNamesItsShareSuggestions() async throws {
    defer { cleanUp() }
    let (accounts, _) = try await twoAccounts(Roots(inbox: inbox))
    #expect(accounts.root.shareSuggestions.accountUserId == "@bob:b")
    await accounts.switchTo(userId: "@alice:a")
    #expect(accounts.root.shareSuggestions.accountUserId == "@alice:a")
  }

  private func ring(account: String?) -> CallRing {
    CallRing(
      roomId: "!call:a", eventId: "$ring", roomName: "Team", isVoice: false,
      expiresAt: Date().addingTimeInterval(CallRing.maximumRingTime), accountUserId: account)
  }

  @Test func answeringARingOfAnotherAccountSwitchesAndOpensItsRoomToJoin() async throws {
    defer { cleanUp() }
    let center = CallCenter()
    let (accounts, _) = try await twoAccounts(Roots(inbox: inbox), center: center)
    await accounts.answer(ring(account: "@alice:a"))
    #expect(accounts.activeUserId == "@alice:a")
    #expect(accounts.root.push.pendingRoomId == "!call:a")
    #expect(accounts.root.push.pendingRoomName == "Team")
    #expect(center.pendingJoinRoomId == "!call:a")
  }

  @Test func answeringARingOfTheAccountOnScreenStays() async throws {
    defer { cleanUp() }
    let center = CallCenter()
    let (accounts, slot) = try await twoAccounts(Roots(inbox: inbox), center: center)
    await accounts.answer(ring(account: "@bob:b"))
    #expect(accounts.rootSlot == slot)
    #expect(center.pendingJoinRoomId == "!call:a")
  }

  @Test func answeringAVoiceRingKeepsItsKind() async throws {
    defer { cleanUp() }
    let center = CallCenter()
    let (accounts, _) = try await twoAccounts(Roots(inbox: inbox), center: center)
    await accounts.answer(
      CallRing(
        roomId: "!call:a", eventId: "$voice", roomName: "Team", isVoice: true,
        expiresAt: Date().addingTimeInterval(CallRing.maximumRingTime),
        accountUserId: "@bob:b"))
    #expect(center.answeredKind(roomId: "!call:a") == true)
  }

  @Test func answeringARingOfUnknownKindDoesNotCallItVideo() async throws {
    defer { cleanUp() }
    let center = CallCenter()
    let (accounts, _) = try await twoAccounts(Roots(inbox: inbox), center: center)
    await accounts.answer(
      CallRing(
        roomId: "!call:a", eventId: "$unknown", roomName: "Team", isVoice: false,
        expiresAt: Date().addingTimeInterval(CallRing.maximumRingTime),
        accountUserId: "@bob:b", isKindKnown: false))
    #expect(center.pendingJoinRoomId == "!call:a")
    #expect(center.answeredKind(roomId: "!call:a") == nil)
  }

  @Test func decliningRecordsTheRingOnTheInjectedCenter() async throws {
    defer { cleanUp() }
    let store = MemoryCallHistory()
    let center = CallCenter(history: store)
    let (accounts, _) = try await twoAccounts(Roots(inbox: inbox), center: center)
    await accounts.decline(ring(account: "@bob:b"))
    let listed = store.records()
    #expect(listed.map(\.outcome) == [.declined])
    #expect(listed.map(\.roomId) == ["!call:a"])
    #expect(listed.map(\.title) == ["Team"])
    #expect(accounts.activeUserId == "@bob:b")
  }

  @Test
  func decliningForAnotherAccountHoldsTheBackgroundUntilTheDeclineEnds()
    async throws
  {
    defer { cleanUp() }
    let background = RecordingAssertions()
    let decliner = ScriptedDecliner()
    decliner.whileDeclining { await background.open }
    let accounts = coordinator(Roots(inbox: inbox), background: background, callDeclining: decliner)
    accounts.startAddingAccount()
    let slot = try #require(accounts.addingSlot)
    await accounts.sessionChanged(.signedIn(userId: "@bob:b"), in: slot)
    await accounts.decline(ring(account: "@alice:a"))
    #expect(decliner.openAssertionsWhenDeclining == ["Decline call"])
    #expect(background.open.isEmpty)
    #expect(background.begun == ["Decline call"])
  }

  @Test(arguments: [(true, false, ["retired"]), (false, false, []), (true, true, [])])
  func theRingSyncHoldIsReleasedWhenTheBackgroundTimeExpires(
    inBackground: Bool, callRuns: Bool, paused: [String]
  ) async throws {
    defer { cleanUp() }
    let background = RecordingAssertions()
    let calls = RecordingRoomCalls()
    let log = EventLog()
    let roots = Roots(inbox: inbox)
    roots.roomCalls = calls
    roots.sync = RecordingSync(log: log)
    let reporter = silentReporter()
    let accounts = coordinator(roots, callSystem: reporter, background: background)
    let lifecycle = accounts.root.lifecycle
    lifecycle.isInBackground = { inBackground }
    lifecycle.isSyncNeeded = { callRuns }
    let ring = ring(account: nil)
    #expect(await reporter.reportIncoming(ring) == .ringing)
    await waitUntil { await calls.watched == ["$ring"] }
    #expect(await log.snapshot().isEmpty)

    await background.expire()
    #expect(await log.snapshot() == paused)

    await log.reset()
    reporter.endIncoming(eventId: ring.eventId, as: .remoteEnded)
    await waitUntil { background.open.isEmpty }
    #expect(await log.snapshot().isEmpty)
    await lifecycle.holdSync()
    await lifecycle.releaseSync()
    #expect(await log.snapshot() == (inBackground && !callRuns ? ["retired"] : []))
  }

  @Test func aRingStillRingingIsWatchedAgainAfterSwitchingBack() async throws {
    defer { cleanUp() }
    let calls = RecordingRoomCalls()
    let roots = Roots(inbox: inbox)
    roots.roomCalls = calls
    let reporter = silentReporter()
    let accounts = coordinator(roots, callSystem: reporter)
    accounts.startAddingAccount()
    let slot = try #require(accounts.addingSlot)
    await accounts.sessionChanged(.signedIn(userId: "@bob:b"), in: slot)
    #expect(await reporter.reportIncoming(ring(account: "@bob:b")) == .ringing)
    await waitUntil { await calls.watched == ["$ring"] }
    await accounts.switchTo(userId: "@alice:a")
    await accounts.switchTo(userId: "@bob:b")
    await waitUntil { await calls.watched == ["$ring", "$ring"] }
  }

  @Test func tappingARingingNotificationAnswersIt() async throws {
    defer { cleanUp() }
    let (accounts, _) = try await twoAccounts(Roots(inbox: inbox))
    let action = try #require(
      NotificationAction(
        actionIdentifier: UNNotificationDefaultActionIdentifier, userText: nil,
        userInfo: ["room_id": "!call:a", "call_ring": ring(account: "@alice:a").payload],
        title: "Team"))
    await accounts.handle(action)
    #expect(accounts.activeUserId == "@alice:a")
    #expect(accounts.callCenter.pendingJoinRoomId == "!call:a")
    accounts.callCenter.pendingJoinRoomId = nil
  }

  @Test func launchRemovesOnlyTheWebStoresOfAccountsNoLongerSignedIn() async throws {
    defer { cleanUp() }
    let gone = MeetWebData.identifier(userId: "@gone:a")
    let kept = MeetWebData.identifier(userId: "@alice:a")
    let removed = Removed()
    let accounts = coordinator(Roots(inbox: inbox), removed: removed, stored: [kept, gone])
    await accounts.webDataSweep?.value
    #expect(removed.identifiers == [gone])
  }

  @Test func aBrokenAccountListKeepsEveryStoreAndTemporaryFile() async throws {
    defer { cleanUp() }
    try FileManager.default.createDirectory(
      at: registry.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("{".utf8).write(to: registry.fileURL)
    let kept = root.appending(path: "Temporary/@bob:b", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
    let removed = Removed()
    let accounts = coordinator(
      Roots(inbox: inbox), removed: removed,
      stored: [MeetWebData.identifier(userId: "@bob:b")])
    await accounts.webDataSweep?.value
    #expect(removed.identifiers.isEmpty)
    #expect(FileManager.default.fileExists(atPath: kept.path(percentEncoded: false)))
  }

  @Test func answeringARingOfASignedOutAccountOpensNothingAndFailsTheCall() async throws {
    defer { cleanUp() }
    let provider = FakeCallProvider()
    let reporter = CallKitReporter(provider: provider, clock: TestClock())
    let center = CallCenter(system: reporter)
    let calls = RecordingRoomCalls()
    let roots = Roots(inbox: inbox)
    roots.roomCalls = calls
    let accounts = coordinator(roots, callCenter: center, callSystem: reporter)
    let gone = ring(account: "@gone:a")
    #expect(await reporter.reportIncoming(gone) == .ringing)
    let id = try #require(provider.incomingIds.last)
    provider.answer(id)
    await accounts.answering?.value
    #expect(provider.endReasons(of: id) == [.failed])
    #expect(center.pendingJoinRoomId == nil)
    #expect(accounts.root.push.pendingRoomId == nil)
    await accounts.answer(gone)
    await accounts.decline(gone)
    #expect(center.pendingJoinRoomId == nil)
    #expect(accounts.root.push.pendingRoomId == nil)
    #expect(await calls.declined.isEmpty)
  }

  private func ringing(_ provider: FakeCallProvider, _ reporter: CallKitReporter) async throws
    -> UUID
  {
    #expect(await reporter.reportIncoming(ring(account: "@alice:a")) == .ringing)
    return try #require(provider.incomingIds.last)
  }

  @Test func anAnswerGivenBeforeTheCoordinatorExistsIsAppliedOnceItAttaches() async throws {
    defer { cleanUp() }
    let provider = FakeCallProvider()
    let reporter = CallKitReporter(provider: provider, clock: TestClock())
    provider.answer(try await ringing(provider, reporter))
    let center = CallCenter(system: reporter)
    let accounts = coordinator(Roots(inbox: inbox), callCenter: center, callSystem: reporter)
    await waitUntil { center.pendingJoinRoomId != nil }
    #expect(center.pendingJoinRoomId == "!call:a")
    #expect(accounts.root.push.pendingRoomId == "!call:a")
  }

  @Test func hangingUpAnAnsweredRingClearsThePendingJoin() async throws {
    defer { cleanUp() }
    let provider = FakeCallProvider()
    let reporter = CallKitReporter(provider: provider, clock: TestClock())
    let center = CallCenter(system: reporter)
    let accounts = coordinator(Roots(inbox: inbox), callCenter: center, callSystem: reporter)
    let id = try await ringing(provider, reporter)
    provider.answer(id)
    await waitUntil { center.pendingJoinRoomId != nil }
    provider.end(id)
    #expect(center.pendingJoinRoomId == nil)
    #expect(accounts.joinExpiry == nil)
  }

  @Test func hangingUpBeforeTheAnswerIsAppliedLeavesNothingToJoin() async throws {
    defer { cleanUp() }
    let provider = FakeCallProvider()
    let reporter = CallKitReporter(provider: provider, clock: TestClock())
    let center = CallCenter(system: reporter)
    let accounts = coordinator(Roots(inbox: inbox), callCenter: center, callSystem: reporter)
    let id = try await ringing(provider, reporter)
    provider.answer(id)
    provider.end(id)
    await accounts.answering?.value
    #expect(accounts.answering != nil)
    #expect(center.pendingJoinRoomId == nil)
    #expect(accounts.joinExpiry == nil)
  }

  @Test func anAnswerThatIsNeverJoinedIsStoredAsMissed() async throws {
    defer { cleanUp() }
    let provider = FakeCallProvider()
    let clock = TestClock()
    let reporter = CallKitReporter(provider: provider, clock: clock)
    let store = MemoryCallHistory()
    let center = CallCenter(system: reporter, history: store)
    let accounts = coordinator(Roots(inbox: inbox), callCenter: center, callSystem: reporter)
    let id = try await ringing(provider, reporter)
    provider.answer(id)
    await waitUntil { center.pendingJoinRoomId != nil }
    clock.advance(by: CallKitReporter.answerTimeout)
    _ = await provider.first { $0 == .ended(id, .failed) }
    #expect(center.pendingJoinRoomId == nil)
    #expect(store.records().map(\.outcome) == [.missed])
    #expect(accounts.activeUserId == "@alice:a")
  }

  @Test func aTappedRingThatIsNeverJoinedExpires() async throws {
    defer { cleanUp() }
    let clock = TestClock()
    let store = MemoryCallHistory()
    let center = CallCenter(history: store)
    let accounts = coordinator(Roots(inbox: inbox), callCenter: center, clock: clock)
    await accounts.answer(ring(account: "@alice:a"))
    clock.advance(by: CallKitReporter.answerTimeout)
    await accounts.joinExpiry?.value
    #expect(center.pendingJoinRoomId == nil)
    #expect(store.records().map(\.outcome) == [.missed])
  }

  @Test func switchingAccountsEndsTheCallBeforeTheOldRootRetires() async throws {
    defer { cleanUp() }
    let log = EventLog()
    let roots = Roots(inbox: inbox)
    roots.sync = RecordingSync(log: log)
    let center = CallCenter()
    let (accounts, _) = try await twoAccounts(roots, center: center)
    await log.reset()
    let session = HoldingCallSession(log: log)
    let call = ActiveCall(session: session, title: "Room")
    await center.start(call, roomId: "!r", system: nil)
    let old = accounts.root
    async let switching: Void = accounts.switchTo(userId: "@alice:a")
    await session.waitUntilEnding()
    #expect(await log.snapshot() == ["ending"])
    #expect(accounts.root === old)
    session.releaseEnd()
    await switching
    #expect(session.ended)
    #expect(await log.snapshot() == ["ending", "ended", "retired"])
    #expect(accounts.root !== old)
  }

  @Test func aSecondaryAccountIsRecordedAvailableWithoutLeavingTheScreen() async throws {
    defer { cleanUp() }
    let stored = try #require(AccountCallAvailability(suiteName: suite))
    let roots = Roots(inbox: inbox)
    let accounts = coordinator(
      roots, calls: stored,
      callAvailability: ScriptedAvailability(["@alice:a": .available, "@bob:b": .unknown]))
    accounts.startAddingAccount()
    let slot = try #require(accounts.addingSlot)
    stored.record(true, for: slot)
    await accounts.sessionChanged(.signedIn(userId: "@bob:b"), in: slot)
    let root = accounts.root
    await accounts.refreshCallAvailability()
    #expect(stored.isAvailable(for: .legacy))
    #expect(stored.isAvailable(for: slot))
    #expect(accounts.root === root)
    #expect(accounts.activeUserId == "@bob:b")
  }

  @Test func decliningAnotherAccountsRingUsesThatSessionAndStays() async throws {
    defer { cleanUp() }
    let decliner = ScriptedDecliner()
    let roots = Roots(inbox: inbox)
    let accounts = coordinator(roots, callDeclining: decliner)
    accounts.startAddingAccount()
    let slot = try #require(accounts.addingSlot)
    await accounts.sessionChanged(.signedIn(userId: "@bob:b"), in: slot)
    let root = accounts.root
    await accounts.decline(ring(account: "@alice:a"))
    #expect(accounts.root === root)
    #expect(accounts.rootSlot == slot)
    #expect(decliner.calls.count == 1)
    #expect(decliner.calls.first?.roomId == "!call:a")
    #expect(decliner.calls.first?.eventId == "$ring")
    #expect(decliner.calls.first?.accountSlot == AccountSlot.legacy.id)
    await accounts.decline(ring(account: "@bob:b"))
    #expect(decliner.calls.count == 1)
    #expect(accounts.root === root)
  }

  @Test func decliningAnotherAccountsRingLeavesTheCallOnScreen()
    async throws
  {
    defer { cleanUp() }
    let decliner = ScriptedDecliner()
    let center = CallCenter()
    let accounts = coordinator(Roots(inbox: inbox), callCenter: center, callDeclining: decliner)
    accounts.startAddingAccount()
    let slot = try #require(accounts.addingSlot)
    await accounts.sessionChanged(.signedIn(userId: "@bob:b"), in: slot)
    let call = ActiveCall(session: SilentSession(), title: "Team")
    await center.start(call, roomId: "!r", system: nil)
    await accounts.decline(ring(account: "@alice:a"))
    #expect(center.call === call)
    #expect(accounts.activeUserId == "@bob:b")
    #expect(decliner.calls.count == 1)
  }

  @Test func switchingToTheDecliningAccountWaitsForTheDecline()
    async throws
  {
    defer { cleanUp() }
    let decliner = ScriptedDecliner()
    let gate = Gate()
    decliner.holdDeclines(on: gate)
    let accounts = coordinator(Roots(inbox: inbox), callDeclining: decliner)
    accounts.startAddingAccount()
    let slot = try #require(accounts.addingSlot)
    await accounts.sessionChanged(.signedIn(userId: "@bob:b"), in: slot)
    let root = accounts.root
    let declining = Task { await accounts.decline(ring(account: "@alice:a")) }
    await waitUntil { !decliner.calls.isEmpty }
    let switching = Task { await accounts.switchTo(userId: "@alice:a") }
    for _ in 0..<100 { await Task.yield() }
    #expect(accounts.root === root)
    gate.open()
    await declining.value
    await switching.value
    #expect(accounts.activeUserId == "@alice:a")
  }

  @Test func signingTheAccountOutDuringItsDeclineLeavesTheScreenAlone()
    async throws
  {
    defer { cleanUp() }
    let decliner = ScriptedDecliner()
    let gate = Gate()
    decliner.holdDeclines(on: gate)
    let accounts = coordinator(Roots(inbox: inbox), callDeclining: decliner)
    accounts.startAddingAccount()
    let slot = try #require(accounts.addingSlot)
    await accounts.sessionChanged(.signedIn(userId: "@bob:b"), in: slot)
    let root = accounts.root
    let declining = Task { await accounts.decline(ring(account: "@alice:a")) }
    await waitUntil { !decliner.calls.isEmpty }
    await accounts.sessionChanged(.signedOut(userId: "@alice:a"), in: .legacy)
    gate.open()
    await declining.value
    #expect(accounts.list.accounts.map(\.userId) == ["@bob:b"])
    #expect(accounts.root === root)
  }

  @Test(arguments: [false, true])
  func anExpiredRingOfAnotherAccountIsMissedOnlyWhenNotHandledElsewhere(elsewhere: Bool)
    async throws
  {
    defer { cleanUp() }
    let decliner = ScriptedDecliner()
    if elsewhere { decliner.answerElsewhere() }
    let store = MemoryCallHistory()
    let reporter = silentReporter()
    let background = RecordingAssertions()
    let accounts = coordinator(
      Roots(inbox: inbox), callCenter: CallCenter(history: store), callSystem: reporter,
      background: background, callDeclining: decliner)
    accounts.startAddingAccount()
    let slot = try #require(accounts.addingSlot)
    await accounts.sessionChanged(.signedIn(userId: "@bob:b"), in: slot)
    reporter.onIncomingEnded?(ring(account: "@alice:a"), .unanswered)
    await accounts.ringCheck?.value
    #expect(decliner.checks.map(\.accountSlot) == [AccountSlot.legacy.id])
    #expect(store.records().map(\.outcome) == (elsewhere ? [] : [.missed]))
    #expect(background.open.isEmpty)
  }

  @Test func declinesOfOneAccountNeverOverlap() async throws {
    defer { cleanUp() }
    let decliner = ScriptedDecliner()
    let gate = Gate()
    decliner.holdDeclines(on: gate)
    let accounts = coordinator(Roots(inbox: inbox), callDeclining: decliner)
    accounts.startAddingAccount()
    let slot = try #require(accounts.addingSlot)
    await accounts.sessionChanged(.signedIn(userId: "@bob:b"), in: slot)
    let first = Task { await accounts.decline(ring(account: "@alice:a")) }
    await waitUntil { !decliner.calls.isEmpty }
    let second = Task { await accounts.decline(ring(account: "@alice:a")) }
    for _ in 0..<100 { await Task.yield() }
    #expect(decliner.calls.count == 1)
    gate.open()
    await first.value
    await second.value
    #expect(decliner.calls.count == 2)
  }
}

private final class MemoryCallHistory: CallHistoryStoring, @unchecked Sendable {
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
    stored.append(record)
  }
}

@MainActor
private final class RecordingAssertions: BackgroundAssertions {
  private(set) var begun: [String] = []
  private(set) var open: [String] = []
  private var expirations: [@MainActor @Sendable () async -> Void] = []

  nonisolated init() {}

  func begin(
    _ name: String, expired: @escaping @MainActor @Sendable () async -> Void
  ) -> @MainActor @Sendable () -> Void {
    expirations.append(expired)
    return begin(name)
  }

  func expire() async {
    for expired in expirations { await expired() }
  }

  func begin(_ name: String) -> @MainActor @Sendable () -> Void {
    begun.append(name)
    open.append(name)
    return { self.open.removeAll { $0 == name } }
  }
}

private actor RecordingRoomCalls: RoomCallRepository {
  var declined: [(String, String)] = []
  var watched: [String] = []
  private var kept: [AsyncStream<IncomingRingSignal>.Continuation] = []

  func incomingRingSignals(roomId: String, ringEventId: String) async -> IncomingRingWatch {
    let (signals, continuation) = AsyncStream<IncomingRingSignal>.makeStream()
    kept.append(continuation)
    watched.append(ringEventId)
    return IncomingRingWatch(signals: signals) { continuation.finish() }
  }

  func isAvailable() async -> Bool { true }

  func decline(roomId: String, notificationEventId: String) async {
    declined.append((roomId, notificationEventId))
  }

  func callStates(roomId: String) async -> AsyncStream<RoomCallState> {
    AsyncStream { $0.finish() }
  }

  func availability() async -> CallAvailability {
    await isAvailable() ? .available : .unknown
  }

  func passiveAvailability() async -> CallAvailability { await availability() }

  func runningCallIsVoice(roomId: String) async -> Bool? { nil }

  func runningCallWindow(roomId: String) async -> RunningCallWindow? { nil }

  func participants(roomId: String, userIds: [String]) async -> [CallParticipant] {
    userIds.map { CallParticipant(id: $0) }
  }

  func open(roomId: String, intent: CallIntent, presentation: CallPresentation)
    async throws(RoomCallError)
    -> any CallWidgetSession
  {
    throw .failed
  }
}

private actor EventLog {
  private(set) var events: [String] = []

  func add(_ event: String) { events.append(event) }

  func reset() { events.removeAll() }

  func snapshot() -> [String] { events }
}

private actor RecordingSync: SyncLifecycle {
  let log: EventLog

  init(log: EventLog) { self.log = log }

  func pauseSync() async { await log.add("retired") }

  func resumeSync() async {}

  func setSendQueueForeground(_ active: Bool) async {}
}

private final class HoldingCallSession: CallWidgetSession, @unchecked Sendable {
  let url = URL(string: "https://call.example.org/room")!
  let userId = "@me:example.org"
  let widgetId: String? = nil
  let log: EventLog
  private let entered = Signal()
  private let release = Gate()
  private let lock = NSLock()
  private var didEnd = false

  init(log: EventLog) { self.log = log }

  var ended: Bool {
    lock.lock()
    defer { lock.unlock() }
    return didEnd
  }

  func messagesToWidget() async -> AsyncStream<String> { AsyncStream { $0.finish() } }

  func receiveFromWidget(_ message: String) async {}

  func end() async {
    markEnded()
    await log.add("ending")
    entered.fire()
    await release.wait()
    await log.add("ended")
  }

  func waitUntilEnding() async { await entered.wait() }

  func releaseEnd() { release.open() }

  private func markEnded() {
    lock.lock()
    didEnd = true
    lock.unlock()
  }
}

private final class Signal: @unchecked Sendable {
  private let fired = OSAllocatedUnfairLock(initialState: false)

  func fire() {
    fired.withLock { $0 = true }
  }

  func wait(sourceLocation: SourceLocation = #_sourceLocation) async {
    await waitUntil(sourceLocation: sourceLocation) { fired.withLock { $0 } }
  }
}

private final class Gate: @unchecked Sendable {
  private let opened = OSAllocatedUnfairLock(initialState: false)

  func wait(sourceLocation: SourceLocation = #_sourceLocation) async {
    await waitUntil(ignoringCancellation: true, sourceLocation: sourceLocation) {
      opened.withLock { $0 }
    }
  }

  func open() {
    opened.withLock { $0 = true }
  }
}
