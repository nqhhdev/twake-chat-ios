import AppShared
import Authentication
import Domain
import DomainTestSupport
import Foundation
import Observation
import RoomTestSupport
import Testing

@testable import MatrixData
@testable import Room
@testable import TwakeChat

@Suite(.serialized)
@MainActor
struct RingHomeserverTests {
  private static let roomId = "!call:example.org"
  private static let me = "@alice:example.org"
  private static let peer = "@bob:example.org"

  private let sessionStore: KeychainSessionStore
  private let storeDirectory: URL
  private let now = Int(Date().timeIntervalSince1970 * 1000)

  init() throws {
    let group = try #require(
      Bundle.main.object(forInfoDictionaryKey: "KeychainAccessGroup") as? String)
    sessionStore = KeychainSessionStore(
      service: "app.twake.ios.chat.tests.ring", accessGroup: group,
      items: InMemoryKeychainItems())
    try sessionStore.delete()
    storeDirectory = FileManager.default.temporaryDirectory
      .appending(path: "RingHomeserverTests-\(UUID().uuidString)", directoryHint: .isDirectory)
  }

  private func cleanUp() {
    try? sessionStore.delete()
    try? FileManager.default.removeItem(at: storeDirectory)
  }

  private func event(
    _ type: String, id: String, sender: String, content: String, stateKey: String? = nil
  ) -> String {
    let key = stateKey.map { #""state_key":"\#($0)","# } ?? ""
    return """
      {"type":"\(type)","event_id":"\(id)","sender":"\(sender)",\(key)\
      "origin_server_ts":\(now),"content":\(content)}
      """
  }

  private func member(_ user: String, device: String, id: String, left: Bool = false) -> String {
    let content =
      left
      ? "{}"
      : """
      {"application":"m.call","call_id":"","scope":"m.room","device_id":"\(device)",\
      "expires":14400000,"foci_preferred":[],\
      "focus_active":{"type":"livekit","focus_selection":"oldest_membership"}}
      """
    return event(
      "org.matrix.msc3401.call.member", id: id, sender: user, content: content,
      stateKey: "_\(user)_\(device)_m.call")
  }

  private func ring(from sender: String) -> String {
    event(
      "org.matrix.msc4075.rtc.notification", id: "$ring", sender: sender,
      content: #"{"notification_type":"ring","lifetime":60000,"sender_ts":\#(now)}"#)
  }

  private func decline(from sender: String) -> String {
    event(
      "org.matrix.msc4310.rtc.decline", id: "$decline", sender: sender,
      content: #"{"m.relates_to":{"rel_type":"m.reference","event_id":"$ring"}}"#)
  }

  private func sync(_ pos: Int, state: [String] = [], timeline: [String]) -> String {
    let joined = [Self.me, Self.peer].map {
      event(
        "m.room.member", id: "$join\($0)", sender: $0, content: #"{"membership":"join"}"#,
        stateKey: $0)
    }
    let create = event(
      "m.room.create", id: "$create", sender: Self.peer, content: #"{"room_version":"11"}"#,
      stateKey: "")
    let required = ([create] + joined + state).joined(separator: ",")
    return """
      {"pos":"\(pos)","lists":{"all_rooms":{"count":1}},"extensions":{},"rooms":{"\(Self.roomId)":{\
      "initial":\(pos == 1),"joined_count":2,"invited_count":0,"bump_stamp":\(pos),\
      "required_state":[\(required)],"timeline":[\(timeline.joined(separator: ","))]}}}
      """
  }

  private func homeserver(_ first: String) throws -> FakeHomeserver {
    let server = try FakeHomeserver(responses: [
      "/logout": (status: "200 OK", body: "{}"), "/sync": (status: "200 OK", body: first),
    ])
    try sessionStore.save(
      StoredSession(
        userId: Self.me, deviceId: "DEVICE", homeserverURL: server.url,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native"))
    return server
  }

  private func repository() -> MatrixAuthenticationRepository {
    MatrixAuthenticationRepository(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: "tests")
  }

  private func proxy(_ repository: MatrixAuthenticationRepository) -> ElementCallProxy {
    ElementCallProxy(
      authentication: repository, fallbackURL: nil, clientId: "tests",
      background: NoAssertions())
  }

  private func signedIn(_ server: FakeHomeserver) async throws -> (
    MatrixAuthenticationRepository, ClientProxy
  ) {
    let repository = repository()
    _ = try #require(try await repository.restoreSession())
    let client = try #require(await repository.clientProxy)
    _ = try await client.startSync()
    await server.waitUntil { _ in
      server.bodies(ofPathEndingWith: "/sync").filter { $0["conn_id"] as? String == "room-list" }
        .count > 1
    }
    return (repository, client)
  }

  nonisolated private func subscriptionRequests(_ server: FakeHomeserver) -> Int {
    server.bodies(ofPathEndingWith: "/sync").filter {
      ($0["room_subscriptions"] as? [String: Any])?["!call:example.org"] != nil
    }.count
  }

  private func incomingRing() -> CallRing {
    CallRing(
      roomId: Self.roomId, eventId: "$ring", roomName: "Team", isVoice: false,
      expiresAt: Date().addingTimeInterval(60))
  }

  @Test(arguments: 1...3)
  func watchingARingSubscribesTheRoomAndEndingItUnsubscribes(run: Int) async throws {
    let timing = StepTimer("ring run \(run)")
    defer { timing.end() }
    defer { cleanUp() }
    let server = try homeserver(sync(1, timeline: [ring(from: Self.peer)]))
    defer { server.stop() }
    let (repository, _) = try await signedIn(server)
    timing.mark("signIn")
    let calls = proxy(repository)
    let watch = await calls.incomingRingSignals(roomId: Self.roomId, ringEventId: "$ring")
    timing.mark("watch")
    await server.waitUntil { _ in self.subscriptionRequests(server) > 0 }
    timing.mark("subscribed")
    #expect(await calls.watchedRooms == [Self.roomId: 1])
    watch.cancel()
    await waitUntil { await calls.watchedRooms.isEmpty }
    timing.mark("unwatched")
    let before = subscriptionRequests(server)
    let again = await calls.incomingRingSignals(roomId: Self.roomId, ringEventId: "$ring")
    timing.mark("watchAgain")
    await server.waitUntil { _ in self.subscriptionRequests(server) > before }
    timing.mark("subscribedAgain")
    #expect(subscriptionRequests(server) > before)
    again.cancel()
    try await repository.logout()
    timing.mark("logout")
  }

  @Test
  func anOwnDeclineElsewhereReachesTheWatcher() async throws {
    defer { cleanUp() }
    let server = try homeserver(sync(1, timeline: [ring(from: Self.peer)]))
    defer { server.stop() }
    let (repository, _) = try await signedIn(server)
    let watch = await proxy(repository).incomingRingSignals(
      roomId: Self.roomId, ringEventId: "$ring")
    server.answer(pathEndingWith: "/sync", with: sync(2, timeline: [decline(from: Self.me)]))
    let seen = await waitForValue { () -> Bool in
      for await signal in watch.signals where signal == .declinedElsewhere { return true }
      return false
    }
    #expect(seen == true)
    watch.cancel()
    try await repository.logout()
  }

  @Test
  func theOtherPersonsDeclineOfAOneToOneRingIsSeen() async throws {
    defer { cleanUp() }
    let server = try homeserver(sync(1, timeline: [ring(from: Self.me)]))
    defer { server.stop() }
    let (repository, client) = try await signedIn(server)
    let (rings, sent) = AsyncStream<String>.makeStream()
    sent.yield("$ring")
    let declines = RingObservation.peerDecline(
      of: rings, roomId: Self.roomId, keeping: client, ownUserId: Self.me)
    server.answer(pathEndingWith: "/sync", with: sync(2, timeline: [decline(from: Self.peer)]))
    let declined = await waitForValue { () -> Bool in
      for await _ in declines { return true }
      return false
    }
    #expect(declined == true)
    sent.finish()
    try await repository.logout()
  }

  @Test
  func aFreshRingSurvivesTheStoredIdleStateAndEndsWithTheCall() async throws {
    defer { cleanUp() }
    let server = try homeserver(sync(1, timeline: [ring(from: Self.peer)]))
    defer { server.stop() }
    let (repository, _) = try await signedIn(server)
    let provider = FakeCallProvider()
    let audio = AudioSessionCoordinator(session: SilentAudioSession())
    let reporter = CallKitReporter(provider: provider, audio: audio, clock: TestClock())
    #expect(await reporter.reportIncoming(incomingRing()) == .ringing)
    let id = try #require(provider.incomingIds.last)
    let model = RoomCallViewModel(
      roomId: Self.roomId, repository: proxy(repository), system: reporter,
      center: CallCenter(audio: audio, system: reporter))
    let watching = Task { await model.watch() }
    server.answer(
      pathEndingWith: "/sync",
      with: sync(
        2, state: [member(Self.peer, device: "PEER", id: "$in")], timeline: []))
    await changes(of: model) { $0.state.isActive }
    #expect(provider.endReasons(of: id).isEmpty)
    server.answer(
      pathEndingWith: "/sync",
      with: sync(
        3, state: [member(Self.peer, device: "PEER", id: "$out", left: true)], timeline: []))
    _ = await provider.first { $0 == .ended(id, .remoteEnded) }
    watching.cancel()
    try await repository.logout()
  }

  private func changes(
    of model: RoomCallViewModel, sourceLocation: SourceLocation = #_sourceLocation,
    until matches: (RoomCallViewModel) -> Bool
  ) async {
    await waitUntil(sourceLocation: sourceLocation) { matches(model) }
  }

  @Test
  func aRingAnsweredElsewhereEndsWithSyncPausedAndSyncPausesAgain() async throws {
    defer { cleanUp() }
    let server = try homeserver(sync(1, timeline: [ring(from: Self.peer)]))
    defer { server.stop() }
    let (repository, _) = try await signedIn(server)
    let (syncCalls, recorded) = AsyncStream<String>.makeStream()
    let spy = SpySync(base: repository, recorded: recorded)
    let provider = FakeCallProvider()
    let audio = AudioSessionCoordinator(session: SilentAudioSession())
    let reporter = CallKitReporter(provider: provider, audio: audio, clock: TestClock())
    let calls = proxy(repository)
    let clock = TestClock()
    let containerURL = storeDirectory.appending(path: "accounts")
    let accounts = AccountsCoordinator(
      registry: AccountRegistry(containerURL: containerURL), legacyUserId: Self.me,
      inbox: nil, callCenter: CallCenter(audio: audio, system: reporter),
      callSystem: reporter, storedWebData: { [] }, removeWebData: { _ in },
      messageTexts: MessageTextCache(), background: NoAssertions(),
      makeRoot: { _, _ in
        RootCoordinator(
          repository: repository, lifecycleClock: clock, sync: spy, roomCalls: calls,
          signInConfiguration: SignInConfiguration(
            registrationURL: nil, workplaceHomeserver: nil, defaultHomeserver: nil,
            privacyURL: URL(string: "https://twake.app/policy")!),
          webAuthenticator: ClosedWebAuthenticator())
      })
    var events = syncCalls.makeAsyncIterator()
    accounts.root.lifecycle.isInBackground = { true }
    accounts.root.lifecycle.phaseChanged(to: .background)
    clock.advance(by: AppLifecycle.gracePeriod)
    #expect(await events.next() == "pause")
    server.answer(
      pathEndingWith: "/sync",
      with: sync(2, state: [member(Self.me, device: "OTHER", id: "$web")], timeline: []))
    #expect(await reporter.reportIncoming(incomingRing()) == .ringing)
    let id = try #require(provider.incomingIds.last)
    #expect(await events.next() == "resume")
    _ = await provider.first { $0 == .ended(id, .answeredElsewhere) }
    #expect(await events.next() == "pause")
    try await repository.logout()
  }
}

private struct NoAssertions: BackgroundAssertions {
  @MainActor func begin(_ name: String) -> @MainActor @Sendable () -> Void { {} }
}

private struct SpySync: SyncLifecycle {
  let base: MatrixAuthenticationRepository
  let recorded: AsyncStream<String>.Continuation

  func pauseSync() async {
    await base.pauseSync()
    recorded.yield("pause")
  }

  func resumeSync() async {
    await base.resumeSync()
    recorded.yield("resume")
  }

  func setSendQueueForeground(_ active: Bool) async {}
}
