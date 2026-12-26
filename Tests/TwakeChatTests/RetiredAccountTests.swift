import AppShared
import Authentication
import AuthenticationTestSupport
import DesignSystem
import Domain
import DomainTestSupport
import Foundation
import MatrixData
import RoomTestSupport
import Testing
import os

@testable import Room
@testable import TwakeChat

private final class CloseLog: Sendable {
  private let closed = OSAllocatedUnfairLock<[String]>(initialState: [])

  var entries: [String] { closed.withLock { $0 } }
  func record(_ entry: String) { closed.withLock { $0.append(entry) } }
}

private final class SpyStore: Closable {
  private let name: String
  private let log: CloseLog

  init(_ name: String, log: CloseLog) {
    self.name = name
    self.log = log
  }

  func close() async { log.record(name) }
}

private final class EndlessExpiry: SessionExpiry {
  private let pipe = AsyncStream<Void>.makeStream()

  func sessionExpirations() async -> AsyncStream<Void> { pipe.stream }
}

private final class IdleRoomList: RoomListRepository {
  func start() async throws(RoomListError) -> AsyncStream<[RoomSummary]> {
    AsyncStream { $0.finish() }
  }
  func accept(roomId: String) async throws(RoomListError) {}
  func decline(roomId: String) async throws(RoomListError) {}
  func setUnread(_ unread: Bool, roomId: String) async throws(RoomListError) {}
  func setFavourite(_ favourite: Bool, roomId: String) async throws(RoomListError) {}
  func setLowPriority(_ lowPriority: Bool, roomId: String) async throws(RoomListError) {}
  func leave(roomId: String) async throws(RoomListError) {}
  func setMuted(_ muted: Bool, roomId: String) async throws(RoomListError) {}
  func stop() async {}
}

private final class WatchedCalls: RoomCallRepository {
  private struct State {
    var asked = 0
    var made = 0
    var followed = 0
    var cancelled: Set<Int> = []
    var isHeld = false
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var asked: Int { state.withLock { $0.asked } }
  var made: Int { state.withLock { $0.made } }
  var followed: Int { state.withLock { $0.followed } }
  var open: Int { state.withLock { $0.made - $0.cancelled.count } }

  func hold() { state.withLock { $0.isHeld = true } }
  func release() { state.withLock { $0.isHeld = false } }

  func incomingRingSignals(roomId: String, ringEventId: String) async -> IncomingRingWatch {
    state.withLock { $0.asked += 1 }
    await waitUntil(ignoringCancellation: true) { !state.withLock { $0.isHeld } }
    let number: Int = state.withLock { state in
      state.made += 1
      return state.made
    }
    let (source, continuation) = AsyncStream<IncomingRingSignal>.makeStream()
    let signals = AsyncStream<IncomingRingSignal>(unfolding: { [state] in
      state.withLock { $0.followed += 1 }
      var iterator = source.makeAsyncIterator()
      return await iterator.next()
    })
    return IncomingRingWatch(signals: signals) { [state] in
      state.withLock { _ = $0.cancelled.insert(number) }
      continuation.finish()
    }
  }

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

  func open(roomId: String, intent: CallIntent, presentation: CallPresentation)
    async throws(RoomCallError)
    -> any CallWidgetSession
  {
    throw .unavailable
  }
}

@MainActor
private final class SilentAssertions: BackgroundAssertions {
  nonisolated init() {}

  func begin(_ name: String) -> @MainActor @Sendable () -> Void { {} }
}

@MainActor
private final class Account {
  weak var root: RootCoordinator?
  weak var repository: FakeAuthenticationRepository?
  weak var expiry: EndlessExpiry?
  weak var roomList: IdleRoomList?
  weak var client: SpyStore?
  weak var messageIndex: SpyStore?

  var isReleased: Bool {
    root == nil && repository == nil && expiry == nil && roomList == nil && client == nil
      && messageIndex == nil
  }
}

@MainActor
private final class Accounts {
  var made: [Account] = []
  let log = CloseLog()
  let calls = WatchedCalls()
  private let inbox: SharedInbox

  init(inbox: SharedInbox) {
    self.inbox = inbox
  }

  func make(_ slot: AccountSlot, _ change: @escaping @Sendable (SessionChange) -> Void)
    -> RootCoordinator
  {
    let number = made.count
    let repository = FakeAuthenticationRepository()
    repository.restoreResult = .success(
      UserSession(
        userId: "@alice:a", deviceId: "DEVICE",
        homeserverURL: URL(string: "https://matrix.example.org")!, accessToken: "token",
        refreshToken: nil))
    let expiry = EndlessExpiry()
    let roomList = IdleRoomList()
    let client = SpyStore("client \(number)", log: log)
    let messageIndex = SpyStore("index \(number)", log: log)
    let root = RootCoordinator(
      repository: repository, roomList: roomList, sessionExpiry: expiry, roomCalls: calls,
      signInConfiguration: SignInConfiguration(
        registrationURL: nil, workplaceHomeserver: nil, defaultHomeserver: nil,
        privacyURL: URL(string: "https://twake.app/policy")!),
      webAuthenticator: ClosedWebAuthenticator(), shares: ShareCenter(inbox: inbox),
      client: client, messageIndex: messageIndex)
    let account = Account()
    account.root = root
    account.repository = repository
    account.expiry = expiry
    account.roomList = roomList
    account.client = client
    account.messageIndex = messageIndex
    made.append(account)
    return root
  }
}

@Suite(.serialized)
@MainActor
struct RetiredAccountTests {
  private let directory: URL
  private let registry: AccountRegistry
  private let inbox: SharedInbox
  private let reporter = CallKitReporter(provider: FakeCallProvider(), clock: TestClock())

  init() {
    directory = FileManager.default.temporaryDirectory.appending(
      path: "RetiredAccountTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    registry = AccountRegistry(containerURL: directory)
    inbox = SharedInbox(root: directory.appending(path: "Inbox", directoryHint: .isDirectory))
  }

  private func cleanUp() {
    try? FileManager.default.removeItem(at: directory)
  }

  private func coordinator(_ roots: Accounts) -> AccountsCoordinator {
    AccountsCoordinator(
      registry: registry, legacyUserId: "@alice:a", inbox: inbox, callCenter: CallCenter(),
      callSystem: reporter,
      temporaryFiles: TemporaryFiles(root: directory.appending(path: "Temporary")),
      storedWebData: { [] }, removeWebData: { _ in }, messageTexts: MessageTextCache(),
      images: DecodedImageCache(), background: SilentAssertions(), makeRoot: roots.make)
  }

  private func use(_ accounts: AccountsCoordinator) async throws {
    await accounts.root.start()
    let screen = try #require(accounts.root.authentication?.screen)
    guard case .signedIn(let signedIn) = screen else {
      Issue.record("not signed in")
      return
    }
    _ = accounts.root.chatList(for: signedIn)
  }

  private func addBob(to accounts: AccountsCoordinator) async throws {
    accounts.startAddingAccount()
    let slot = try #require(accounts.addingSlot)
    await accounts.sessionChanged(.signedIn(userId: "@bob:b"), in: slot)
  }

  private func ringAlice() async {
    let ring = CallRing(
      roomId: "!call:a", eventId: "$ring", roomName: "Team", isVoice: false,
      expiresAt: Date().addingTimeInterval(30), accountUserId: "@alice:a")
    #expect(await reporter.reportIncoming(ring) == .ringing)
  }

  @Test func aSwitchFreesTheAccountLeftBehind() async throws {
    defer { cleanUp() }
    let roots = Accounts(inbox: inbox)
    let accounts = coordinator(roots)
    try await use(accounts)
    try await addBob(to: accounts)
    await waitUntil { roots.made[0].isReleased }
    #expect(roots.log.entries == ["client 0", "index 0"])

    try await use(accounts)
    await accounts.switchTo(userId: "@alice:a")
    await waitUntil { roots.made[1].isReleased }
    #expect(roots.log.entries == ["client 0", "index 0", "client 1", "index 1"])
    #expect(roots.made[2].root != nil)
  }

  @Test func aSignOutFreesTheSignedOutAccount() async throws {
    defer { cleanUp() }
    let roots = Accounts(inbox: inbox)
    let accounts = coordinator(roots)
    try await addBob(to: accounts)
    try await use(accounts)
    await accounts.sessionChanged(.signedOut(userId: "@bob:b"), in: accounts.rootSlot)
    await waitUntil { roots.made[1].isReleased }
    #expect(roots.log.entries.contains("index 1"))
    #expect(roots.made[2].root != nil)
  }

  @Test func signingOutTheOnlyAccountClosesItsMessageIndex() async throws {
    defer { cleanUp() }
    let roots = Accounts(inbox: inbox)
    let accounts = coordinator(roots)
    await accounts.sessionChanged(.signedOut(userId: "@alice:a"), in: accounts.rootSlot)
    #expect(roots.log.entries == ["index 0"])
  }

  @Test func retiringEndsTheSessionExpiryWatch() async throws {
    defer { cleanUp() }
    let roots = Accounts(inbox: inbox)
    let accounts = coordinator(roots)
    await accounts.root.start()
    let watch = try #require(accounts.root.expiryWatch)
    await accounts.root.retire()
    let ended = await waitForValue { () -> Bool in
      await watch.value
      return true
    }
    #expect(ended == true)
  }

  @Test func aSignOutCancelsTheRingWatch() async throws {
    defer { cleanUp() }
    let roots = Accounts(inbox: inbox)
    let accounts = coordinator(roots)
    await ringAlice()
    await waitUntil { roots.calls.followed > 0 }
    await accounts.sessionChanged(.signedOut(userId: "@alice:a"), in: accounts.rootSlot)
    await waitUntil { roots.calls.open == 0 }
  }

  @Test func aSignOutCancelsARingWatchStillBeingSetUp() async throws {
    defer { cleanUp() }
    let roots = Accounts(inbox: inbox)
    let accounts = coordinator(roots)
    roots.calls.hold()
    await ringAlice()
    await waitUntil { roots.calls.asked == 1 }
    await accounts.sessionChanged(.signedOut(userId: "@alice:a"), in: accounts.rootSlot)
    roots.calls.release()
    await waitUntil { roots.calls.made == 1 }
    await waitUntil { roots.calls.open == 0 }
    #expect(roots.calls.followed == 0)
  }

  @Test func addingAnAccountCancelsTheRingWatchAndFreesTheAccountLeft() async throws {
    defer { cleanUp() }
    let roots = Accounts(inbox: inbox)
    let accounts = coordinator(roots)
    await ringAlice()
    await waitUntil { roots.calls.followed > 0 }
    try await addBob(to: accounts)
    await waitUntil { roots.calls.open == 0 && roots.made[0].isReleased }
  }
}
