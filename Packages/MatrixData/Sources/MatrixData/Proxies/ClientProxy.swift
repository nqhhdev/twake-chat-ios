import AppShared
import Domain
import Foundation
import MatrixRustSDK
import os

/// Wraps the SDK `Client` of one signed-in session and its sync service (ADR 0006). Nothing public on it uses an SDK
/// type.
///
/// The client's stores live under `storeDirectory`: production passes AppShared's App Group SDK directory (ADR 0007),
/// tests a temporary one. The store is opened with the SDK's cross-process lock so the app and the extension can
/// share it (ADR 0007); `lockHolderName` names this process. The pinned SDK refuses that lock without a session
/// delegate, so the client reads its session from `sessionStore` and saves refreshed tokens there
/// (`KeychainClientSessionDelegate`), never re-creating a session that sign-out deleted.
public final class ClientProxy: Sendable {
  let client: Client
  let focusKeys = FocusKeys()
  private let meetingMemory = MeetingCardMemory()
  var meetingCards: MeetingCards { meetingMemory.cards }
  let drafts = DraftCache()
  private let sync: SyncServiceHolder
  public let syncStates: AsyncStream<SyncState>
  /// Keeps the SDK's delegate registration alive for as long as this proxy lives.
  private let authErrorHandle = OSAllocatedUnfairLock<TaskHandle?>(initialState: nil)
  private let sendQueues: SendQueueDriver?
  let queuesResumed: OSAllocatedUnfairLock<(@Sendable () -> Void)?>
  private let work = OSAllocatedUnfairLock(initialState: 0)
  let uploads = UploadGate()
  let roomKeyUploadOverride = OSAllocatedUnfairLock<RoomKeyUpload?>(initialState: nil)

  private init(client: Client, watchesSendQueue: Bool) {
    self.client = client
    let pipe = AsyncStream<SyncState>.makeStream(bufferingPolicy: .bufferingNewest(8))
    syncStates = pipe.stream
    sync = SyncServiceHolder(states: pipe.continuation)
    if watchesSendQueue {
      client.enableSendQueueUploadProgress(enable: true)
    }
    let resumed = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)
    queuesResumed = resumed
    sendQueues =
      watchesSendQueue
      ? SendQueueDriver(client: client, willEnable: { resumed.withLock { $0 }?() }) : nil
  }

  deinit {
    sendQueues?.stop()
  }

  /// Calls `handler` when the server refuses this session's token for good (the device was signed out elsewhere).
  /// A soft logout, where the server only asks for the token to be renewed, is not reported. A later call replaces
  /// the handler.
  func onSessionExpired(_ handler: @escaping @Sendable () -> Void) {
    let handle = try? client.setDelegate(delegate: AuthErrorDelegate(onHardLogout: handler))
    authErrorHandle.withLock { $0 = handle }
  }

  /// The signed-in user's Matrix id.
  public var userId: String {
    get throws { try client.userId() }
  }

  /// The signed-in device's id.
  public var deviceId: String {
    get throws { try client.deviceId() }
  }

  /// Signs in with a password and returns the proxy with the SDK session to save. The Flutter app offers it only on
  /// a homeserver without SSO. The username goes to the server unchanged: a plain localpart or a full `@user:server`.
  static func login(
    homeserver: URL, username: String, password: String, initialDeviceName: String,
    storeDirectory: URL, sessionStore: KeychainSessionStore, lockHolderName: String,
    requestTimeout: Duration? = nil
  ) async throws -> (ClientProxy, Session) {
    let builder = ClientBuilder()
      .serverNameOrHomeserverUrl(serverNameOrUrl: homeserver.absoluteString)
    let client = try await makeClient(
      builder, storeDirectory: storeDirectory, sessionStore: sessionStore,
      lockHolderName: lockHolderName, signingIn: true, requestTimeout: requestTimeout)
    try await client.login(
      username: username, password: password, initialDeviceName: initialDeviceName, deviceId: nil)
    return (ClientProxy(client: client, watchesSendQueue: true), try client.session())
  }

  /// Builds a client on `homeserver` and starts an SSO sign-in on it. The returned sign-in holds the client until
  /// `finishSSO` turns it into a proxy.
  static func startSSO(
    homeserver: URL, identityProviderId: String?, redirectURL: URL, storeDirectory: URL,
    sessionStore: KeychainSessionStore, lockHolderName: String, requestTimeout: Duration? = nil
  ) async throws -> PendingSSOLogin {
    let builder = ClientBuilder()
      .serverNameOrHomeserverUrl(serverNameOrUrl: homeserver.absoluteString)
    let client = try await makeClient(
      builder, storeDirectory: storeDirectory, sessionStore: sessionStore,
      lockHolderName: lockHolderName, signingIn: true, requestTimeout: requestTimeout)
    let handler = try await client.startSsoLogin(
      redirectUrl: redirectURL.absoluteString, idpId: identityProviderId)
    return PendingSSOLogin(client: client, handler: handler)
  }

  /// Finishes `pending` with the web session's callback URL (it reads the `loginToken` from it) and returns the
  /// proxy with the SDK session to save.
  static func finishSSO(_ pending: PendingSSOLogin, callbackURL: URL) async throws -> (
    ClientProxy, Session
  ) {
    try await pending.handler.finish(callbackUrl: callbackURL.absoluteString)
    return (
      ClientProxy(client: pending.client, watchesSendQueue: true), try pending.client.session()
    )
  }

  /// Opens the store again and restores a saved session in a new client.
  static func restore(
    session: Session, storeDirectory: URL, sessionStore: KeychainSessionStore,
    lockHolderName: String, requestTimeout: Duration? = nil
  ) async throws -> ClientProxy {
    let builder = ClientBuilder().homeserverUrl(url: session.homeserverUrl)
    let client = try await makeClient(
      builder, storeDirectory: storeDirectory, sessionStore: sessionStore,
      lockHolderName: lockHolderName, signingIn: false,
      storedIsNative: session.slidingSyncVersion != .none, deviceId: session.deviceId,
      requestTimeout: requestTimeout)
    try await client.restoreSession(session: session)
    let sends = sendsQueuedMessages(lockHolderName)
    if !sends { await client.enableAllSendQueues(enable: false) }
    return ClientProxy(client: client, watchesSendQueue: sends)
  }

  static func sendsQueuedMessages(_ lockHolderName: String) -> Bool {
    !["nse", "decline"].contains(lockHolderName)
  }

  /// Starts the client's sync service once and returns its room list service; later calls reuse the running service.
  func startSync(
    beforeRunning: @Sendable () async -> Void = {}
  ) async throws -> RoomListService {
    try await sync.start(client: client, beforeRunning: beforeRunning).roomListService()
  }

  func room(id: String, timeout: Duration = .seconds(10)) async throws -> Room? {
    if let room = try client.getRoom(roomId: id), room.displayName() != nil { return room }
    let wasStored = try client.getRoom(roomId: id) != nil
    let began = ContinuousClock.now
    var startFailure: (any Error)?
    do { _ = try await startSync() } catch { startFailure = error }
    while true {
      let isSyncDown = await sync.isDown
      let waited = ContinuousClock.now - began
      if let room = try client.getRoom(roomId: id),
        room.displayName() != nil
          || Self.acceptsNamelessRoom(
            wasStored: wasStored, startFailed: startFailure != nil, isSyncDown: isSyncDown,
            waited: waited, timeout: timeout)
      {
        return room
      }
      if let startFailure { throw startFailure }
      guard waited < timeout else { return nil }
      try await Task.sleep(for: Self.roomPollPause)
    }
  }

  static func acceptsNamelessRoom(
    wasStored: Bool, startFailed: Bool, isSyncDown: Bool, waited: Duration, timeout: Duration
  ) -> Bool {
    startFailed || waited >= timeout || wasStored && (isSyncDown || waited >= storedRoomPatience)
  }

  private static let storedRoomPatience: Duration = .seconds(2)

  private static let roomPollPause: Duration = .milliseconds(100)

  func hasJoinedRoom(id: String, timeout: Duration) async throws -> Bool {
    try await room(id: id, timeout: timeout)?.membership() == .joined
  }

  func roomIdsOnceLoaded() async -> Set<String>? {
    guard let service = await sync.current(),
      let list = try? await service.roomListService().allRooms(),
      let loading = try? list.loadingState(listener: IgnoredRoomListLoading())
    else { return nil }
    loading.stateStream.cancel()
    guard case .loaded = loading.state,
      let request = ClientServerRequest.make(client: client, path: "joined_rooms"),
      let answer = await ClientServerRequest.answer(request)
    else { return nil }
    return MessageIndex.knownRooms(
      local: client.rooms().map { $0.id() }, status: answer.0, body: answer.1)
  }

  /// Keeps SDK objects that feed on the running sync (a room list, its controller and its entries `TaskHandle`) until
  /// sync stops, which cancels the handle and releases them while the client is still alive: the SDK aborts the
  /// process when a room list is freed after its client. Returns `false`, keeping nothing, when sync is not running
  /// (it stopped meanwhile); the caller then cancels and drops them itself.
  func keepWhileSyncing(_ objects: SyncBoundObjects) async -> Bool {
    await sync.keep(objects)
  }

  /// Cancels and releases the objects kept with `keepWhileSyncing` under this `SyncBoundObjects.id` before sync stops,
  /// while the client is alive (a room's timeline when its screen closes). Does nothing when they are no longer kept.
  func release(_ id: UUID) async {
    await sync.release(id)
  }

  func reconnections() async -> AsyncStream<Void> {
    await sync.reconnections()
  }

  @discardableResult
  func pauseSync(
    within limit: Duration = ClientProxy.syncStopLimit,
    delayedBy delay: @escaping @Sendable () async -> Void = {}
  ) async -> Bool {
    await sync.pause(within: limit, delayedBy: delay)
  }

  static let syncStopLimit: Duration = .seconds(5)

  func isOffline() async -> Bool {
    await sync.isOffline
  }

  func clearCaches() async throws {
    sendQueues?.stop()
    try await client.clearCaches(syncService: await sync.current())
  }

  func unsentWork(threadDrafts: Set<ThreadDraft>) async -> UnsentWork? {
    let unsent = UnsentCounter()
    do {
      try await client.subscribeToSendQueueUpdates(listener: unsent).cancel()
      var drafts = 0
      for room in client.rooms() {
        if try await Self.hasDraft(in: room, threadRoot: nil) { drafts += 1 }
      }
      for draft in threadDrafts {
        guard let room = try client.getRoom(roomId: draft.roomId) else { continue }
        if try await Self.hasDraft(in: room, threadRoot: draft.threadRoot) { drafts += 1 }
      }
      return UnsentWork(messages: unsent.count + work.withLock { $0 }, drafts: drafts)
    } catch {
      DebugLog.failure("unsentWork", error)
      return nil
    }
  }

  private static func hasDraft(in room: Room, threadRoot: String?) async throws -> Bool {
    try await room.loadComposerDraft(threadRoot: threadRoot)?.plainText.isEmpty == false
  }

  /// Starts the paused sync service again. Does nothing when sync was never started or was stopped for good.
  func resumeSync() async {
    await sync.resume()
  }

  func beginWork() {
    work.withLock { $0 += 1 }
  }

  func endWork() {
    work.withLock { $0 -= 1 }
  }

  func hasPendingWork() async -> Bool {
    if work.withLock({ $0 > 0 }) { return true }
    let unsent = UnsentCounter()
    let subscription = try? await client.subscribeToSendQueueUpdates(listener: unsent)
    subscription?.cancel()
    return unsent.count > 0
  }

  func stopSync() async {
    await sync.close()
  }

  func close() async {
    uploads.close()
    sendQueues?.stop()
    await client.enableAllSendQueues(enable: false)
    await sync.close()
  }

  func isSendQueueEnabled(roomId: String) async -> Bool? {
    guard let room = try? client.getRoom(roomId: roomId), await SendQueues.prepare(room) else {
      return nil
    }
    return room.isSendQueueEnabled()
  }

  func logout(
    savingKeys: Bool = true,
    stopLimit: Duration = ClientProxy.syncStopLimit,
    finalStopLimit: Duration = ClientProxy.syncStopLimit,
    answerLimit: Duration = ClientProxy.logoutAnswerLimit,
    answerClock: any Clock<Duration> = ContinuousClock(),
    delayingStop: @escaping @Sendable () async -> Void = {}
  ) async throws {
    uploads.close()
    sendQueues?.stop()
    await client.enableAllSendQueues(enable: false)
    if savingKeys { _ = await uploadPendingRoomKeys() }
    let stopped = await sync.close(within: stopLimit, delayedBy: delayingStop)
    var failure: (any Error)?
    do {
      try await ServerAnswer.wait(within: answerLimit, clock: answerClock) { [client] in
        try await client.logout()
      }
    } catch {
      failure = error
    }
    if !stopped { await sync.close(within: finalStopLimit) }
    if let failure { throw failure }
  }

  static let backupStallLimit: Duration = .seconds(30)

  static let backupOfflineLimit: Duration = .seconds(10)

  static let backupUploadLimit: Duration = .seconds(300)

  static let logoutAnswerLimit: Duration = .seconds(10)

  private var roomKeyUpload: RoomKeyUpload {
    roomKeyUploadOverride.withLock { $0 } ?? RoomKeyUpload(client.encryption())
  }

  func saveRoomKeys() async -> Bool {
    guard roomKeyUpload.isEnabled() else {
      return client.rooms().allSatisfy { room in
        let membership = room.membership()
        if membership == .invited || membership == .knocked { return true }
        return room.encryptionState() == .notEncrypted
      }
    }
    return await uploadPendingRoomKeys()
  }

  private func uploadPendingRoomKeys() async -> Bool {
    let upload = roomKeyUpload
    guard upload.isEnabled() else { return true }
    let sync = sync
    let isOffline: @Sendable () async -> Bool = { await sync.isOffline }
    do {
      try await withStallTimeout(
        stall: Self.backupStallLimit, offline: Self.backupOfflineLimit,
        total: Self.backupUploadLimit, clock: upload.clock,
        isOffline: isOffline
      ) { report in
        try await upload.wait(report)
      }
      return true
    } catch {
      DebugLog.failure("waitForBackupUploadSteadyState", error)
      return false
    }
  }

  func enableSendQueues(_ enable: Bool = true) async {
    await client.enableAllSendQueues(enable: enable)
  }

  func setSendQueueForeground(_ active: Bool) {
    sendQueues?.setForeground(active)
  }

  private static func makeClient(
    _ builder: ClientBuilder, storeDirectory: URL, sessionStore: KeychainSessionStore,
    lockHolderName: String, signingIn: Bool, storedIsNative: Bool = true, deviceId: String? = nil,
    requestTimeout: Duration?
  ) async throws -> Client {
    switch ClientBuildFlagsFactory.route(lockHolderName: lockHolderName, signingIn: signingIn) {
    case .signInBuild:
      return try await build(
        builder, storeDirectory: storeDirectory, sessionStore: sessionStore,
        lockHolderName: lockHolderName, mode: .signIn, storedIsNative: storedIsNative,
        deviceId: deviceId, requestTimeout: requestTimeout)
    case .appRestoreBuild:
      return try await build(
        builder, storeDirectory: storeDirectory, sessionStore: sessionStore,
        lockHolderName: lockHolderName, mode: .restore(.app), storedIsNative: storedIsNative,
        deviceId: deviceId, requestTimeout: requestTimeout)
    case .boundedRestoreBuild:
      return try await build(
        builder, storeDirectory: storeDirectory, sessionStore: sessionStore,
        lockHolderName: lockHolderName, mode: .restore(.decline), storedIsNative: storedIsNative,
        deviceId: deviceId, requestTimeout: requestTimeout)
    case .notificationConstrainedBuild:
      return try await buildNotification(
        builder, storeDirectory: storeDirectory, sessionStore: sessionStore,
        lockHolderName: lockHolderName, storedIsNative: storedIsNative, deviceId: deviceId,
        requestTimeout: requestTimeout)
    }
  }

  private static func build(
    _ builder: ClientBuilder, storeDirectory: URL, sessionStore: KeychainSessionStore,
    lockHolderName: String, mode: ClientSessionMode,
    storedIsNative: Bool = true, deviceId: String?, requestTimeout: Duration?
  ) async throws -> Client {
    let flags = ClientBuildFlagsFactory.flags(
      mode: mode, storedIsNative: storedIsNative, requestTimeout: requestTimeout)
    return try await finish(
      try rooted(
        builder, storeDirectory: storeDirectory, sessionStore: sessionStore,
        lockHolderName: lockHolderName, deviceId: deviceId),
      flags: flags)
  }

  private static func buildNotification(
    _ builder: ClientBuilder, storeDirectory: URL, sessionStore: KeychainSessionStore,
    lockHolderName: String, storedIsNative: Bool, deviceId: String?, requestTimeout: Duration?
  ) async throws -> Client {
    let flags = ClientBuildFlagsFactory.flags(
      mode: .restore(.notificationExtension), storedIsNative: storedIsNative,
      requestTimeout: requestTimeout)
    return try await finish(
      try rooted(
        builder, storeDirectory: storeDirectory, sessionStore: sessionStore,
        lockHolderName: lockHolderName, deviceId: deviceId),
      flags: flags)
  }

  private static func rooted(
    _ builder: ClientBuilder, storeDirectory: URL, sessionStore: KeychainSessionStore,
    lockHolderName: String, deviceId: String?
  ) throws -> ClientBuilder {
    let dataDirectory = storeDirectory.appending(path: "data", directoryHint: .isDirectory)
    let cacheDirectory = storeDirectory.appending(path: "cache", directoryHint: .isDirectory)
    for directory in [dataDirectory, cacheDirectory] {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    BackupExclusion.exclude(storeDirectory)
    let delegate = KeychainClientSessionDelegate(sessionStore: sessionStore, deviceId: deviceId)
    return
      builder
      .sessionPaths(
        dataPath: dataDirectory.path(percentEncoded: false),
        cachePath: cacheDirectory.path(percentEncoded: false)
      )
      .threadsEnabled(enabled: true, threadSubscriptions: false)
      .crossProcessLockConfig(crossProcessLockConfig: .multiProcess(holderName: lockHolderName))
      .setSessionDelegate(sessionDelegate: delegate)
  }

  private static func finish(_ builder: ClientBuilder, flags: ClientBuildFlags) async throws
    -> Client
  {
    var builder = builder.slidingSyncVersionBuilder(
      versionBuilder: ClientBuildFlagsFactory.versionBuilder(flags.slidingSync))
    if flags.memoryConstrained {
      builder = builder.systemIsMemoryConstrained()
    }
    if let request = flags.request {
      builder = builder.requestConfig(
        config: RequestConfig(
          retryLimit: request.retryLimit, timeout: request.timeout, maxConcurrentRequests: nil,
          maxRetryTime: request.maxRetryTime, readTimeout: request.readTimeout))
    }
    return try await builder.build()
  }
}

/// An SSO sign-in that was started: the client it runs on and the SDK handler that finishes it.
struct PendingSSOLogin: Sendable {
  let client: Client
  let handler: SsoHandler

  /// The URL to open in the web authentication session.
  var url: URL? { URL(string: handler.url()) }
}

/// SDK objects that live only while sync runs: `entries` is cancelled and `objects` released when sync stops.
struct SyncBoundObjects: Sendable {
  let entries: TaskHandle
  let objects: [any Sendable]
  /// Names these objects for `ClientProxy.release(_:)`.
  let id = UUID()
  var onCancel: @Sendable () -> Void = {}

  /// Cancels `entries` and waits until its task has ended. The SDK's room list entries task borrows the room list, and
  /// cancelling only asks it to stop: a list freed while the task still ran crashed inside the SDK. Call this before
  /// dropping `objects`. It gives up after a second, as a task that never ends must not block sign-out.
  func cancelEntries() async {
    entries.cancel()
    await Self.waitUntilFinished(clock: ContinuousClock()) { entries.isFinished() }
    onCancel()
  }

  static func waitUntilFinished<C: Clock>(
    within limit: Duration = .seconds(1), clock: C, isFinished: () -> Bool
  ) async where C.Duration == Duration {
    let deadline = clock.now.advanced(by: limit)
    while !isFinished(), clock.now < deadline {
      try? await clock.sleep(for: .milliseconds(2))
      await Task.yield()
    }
  }
}

private final class UnsentCounter: SendQueueRoomUpdateListener {
  private let unsent = OSAllocatedUnfairLock(initialState: 0)

  var count: Int { unsent.withLock { $0 } }

  func onUpdate(roomId: String, update: RoomSendQueueUpdate) {
    guard case .newLocalEvent = update else { return }
    unsent.withLock { $0 += 1 }
  }
}

struct RoomKeyUpload: Sendable {
  var isEnabled: @Sendable () -> Bool
  var wait: @Sendable (_ report: @escaping @Sendable (Int) -> Void) async throws -> Void
  var clock: any Clock<Duration> = ContinuousClock()
}

extension RoomKeyUpload {
  fileprivate init(_ encryption: Encryption) {
    self.init(
      isEnabled: { encryption.backupState() == .enabled },
      wait: { report in
        try await encryption.waitForBackupUploadSteadyState(
          progressListener: BackupProgress(report))
      })
  }
}

private final class BackupProgress: BackupSteadyStateListener, Sendable {
  private let report: @Sendable (Int) -> Void

  init(_ report: @escaping @Sendable (Int) -> Void) {
    self.report = report
  }

  func onUpdate(status: BackupUploadState) {
    if case .uploading(let backedUpCount, _) = status { report(Int(backedUpCount)) }
  }
}

private final class SyncStateBridge: SyncServiceStateObserver, @unchecked Sendable {
  private let forward: @Sendable (SyncServiceState) -> Void

  init(_ forward: @escaping @Sendable (SyncServiceState) -> Void) {
    self.forward = forward
  }

  func onUpdate(state: SyncServiceState) {
    forward(state)
  }
}

private actor RestartHook {
  private var action: @Sendable () async -> Void = {}

  func set(_ action: @escaping @Sendable () async -> Void) {
    self.action = action
  }

  func run() async {
    await action()
  }
}

/// Builds and starts at most one `SyncService` per client, also when two callers start it together, and stops it.
/// Stopping first releases the objects kept with `keep(_:)`. Once closed (logout), it stops and never starts again.
private actor SyncServiceHolder {
  private var running: Task<SyncService, any Error>?
  private var starting: Task<Void, Never>?
  private var stopping: Task<Void, Never>?
  private var kept: [SyncBoundObjects] = []
  private var isClosed = false
  private var acceptsRecovery = true
  private(set) var isOffline = false
  var isDown: Bool {
    !acceptsRecovery || lastState == .offline || lastState == .error || lastState == .terminated
  }
  private var bridge: SyncStateBridge?
  private var lastState: SyncState?
  private var reconnectWaiters: [UUID: AsyncStream<Void>.Continuation] = [:]
  private var stateHandle: TaskHandle?
  private let states: AsyncStream<SyncState>.Continuation
  private let restart: RestartHook
  private let recovery: SyncRecovery

  struct Closed: Error {}

  init(states: AsyncStream<SyncState>.Continuation) {
    self.states = states
    let hook = RestartHook()
    restart = hook
    recovery = SyncRecovery(start: { await hook.run() })
  }

  func keep(_ objects: SyncBoundObjects) -> Bool {
    guard !isClosed, running != nil else { return false }
    kept.append(objects)
    return true
  }

  func release(_ id: UUID) async {
    guard let index = kept.firstIndex(where: { $0.id == id }) else { return }
    let objects = kept.remove(at: index)
    await objects.cancelEntries()
  }

  func start(
    client: Client, beforeRunning: @Sendable () async -> Void
  ) async throws -> SyncService {
    guard !isClosed else { throw Closed() }
    await restart.set { [weak self] in
      await self?.restartRunning()
    }
    await beforeRunning()
    guard !isClosed else { throw Closed() }
    let task =
      running
      ?? Task {
        let service = try await client.syncService().withOfflineMode().finish()
        let bridge = SyncStateBridge { [weak self = self] state in
          guard let self else { return }
          Task { await self.note(state) }
        }
        self.bridge = bridge
        self.stateHandle = service.state(listener: bridge)
        await service.start()
        return service
      }
    running = task
    do {
      return try await task.value
    } catch {
      if running == task { running = nil }
      throw error
    }
  }

  private func note(_ state: SyncServiceState) async {
    let mapped = SyncStateMapping.domain(state)
    DebugLog.syncState(mapped)
    states.yield(mapped)
    isOffline = mapped == .offline
    if mapped == .running, let lastState, lastState != .running {
      for waiter in reconnectWaiters.values { waiter.yield() }
    }
    lastState = mapped
    guard acceptsRecovery else { return }
    await recovery.receive(mapped)
  }

  func reconnections() -> AsyncStream<Void> {
    let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let id = UUID()
    reconnectWaiters[id] = continuation
    continuation.onTermination = { [weak self] _ in
      Task { await self?.forgetReconnectWaiter(id) }
    }
    return stream
  }

  private func forgetReconnectWaiter(_ id: UUID) {
    reconnectWaiters[id] = nil
  }

  private func restartRunning() async {
    guard acceptsRecovery, let task = running, let service = try? await task.value else { return }
    guard acceptsRecovery else { return }
    await startAgain(service).value
  }

  private func startAgain(_ service: SyncService) -> Task<Void, Never> {
    let task = Task { await service.start() }
    starting = task
    return task
  }

  /// The running sync service, if any, for `Client.clearCaches(syncService:)`.
  func current() async -> SyncService? {
    guard let task = running else { return nil }
    return try? await task.value
  }

  /// Stops the SDK sync service but keeps it and what it feeds, so `resume` continues the same room lists and timelines.
  func pause(
    within limit: Duration, delayedBy delay: @escaping @Sendable () async -> Void
  ) async -> Bool {
    acceptsRecovery = false
    await recovery.cancelPending()
    guard let task = running, let service = try? await task.value else { return true }
    return await Self.finishes(within: limit) {
      await delay()
      await service.stop()
    }
  }

  private static func finishes(
    within limit: Duration, _ work: @escaping @Sendable () async -> Void
  ) async -> Bool {
    let (results, result) = AsyncStream<Bool>.makeStream()
    Task {
      await work()
      result.yield(true)
    }
    let timer = Task {
      try await Task.sleep(for: limit)
      result.yield(false)
    }
    defer { timer.cancel() }
    var first = results.makeAsyncIterator()
    return await first.next() ?? false
  }

  func resume() async {
    guard !isClosed else { return }
    acceptsRecovery = true
    guard let task = running, let service = try? await task.value else { return }
    guard acceptsRecovery else { return }
    let started = startAgain(service)
    _ = await Self.finishes(within: ClientProxy.syncStopLimit) { await started.value }
  }

  @discardableResult
  func stop(
    within limit: Duration = ClientProxy.syncStopLimit,
    delayedBy delay: @escaping @Sendable () async -> Void = {}
  ) async -> Bool {
    acceptsRecovery = false
    await recovery.cancelPending()
    stateHandle?.cancel()
    stateHandle = nil
    bridge = nil
    for waiter in reconnectWaiters.values { waiter.finish() }
    reconnectWaiters = [:]
    let released = kept
    kept = []
    for objects in released { await objects.cancelEntries() }
    if let task = running {
      running = nil
      let started = starting
      stopping = Task {
        guard let service = try? await task.value else { return }
        await started?.value
        await delay()
        await service.stop()
      }
    }
    guard let stopping else { return true }
    return await Self.finishes(within: limit) { await stopping.value }
  }

  @discardableResult
  func close(
    within limit: Duration = ClientProxy.syncStopLimit,
    delayedBy delay: @escaping @Sendable () async -> Void = {}
  ) async -> Bool {
    isClosed = true
    return await stop(within: limit, delayedBy: delay)
  }
}

/// Lets the SDK read the saved session and save refreshed tokens in the Keychain, as the multi-process lock requires.
/// A save only updates the saved item of the same user and device and never adds one, so a callback that arrives after
/// sign-out deleted the item (from this or another process) is dropped. Nothing here logs; a save that fails is dropped,
/// and the next restore uses the last saved tokens.
final class KeychainClientSessionDelegate: ClientSessionDelegate {
  private let sessionStore: KeychainSessionStore
  private let deviceId: String?

  init(sessionStore: KeychainSessionStore, deviceId: String? = nil) {
    self.sessionStore = sessionStore
    self.deviceId = deviceId
  }

  func retrieveSessionFromKeychain(userId: String) throws -> Session {
    guard let stored = try sessionStore.load(), stored.userId == userId,
      deviceId.map({ $0 == stored.deviceId }) ?? true
    else {
      throw ClientError.Generic(msg: "No saved session for this user", details: nil)
    }
    return UserSessionMapper.sdkSession(from: stored)
  }

  /// Keeps the SSO issuer of the saved record of that device: the SDK session does not hold it (ADR 0021).
  func saveSessionInKeychain(session: Session) {
    let saved = try? sessionStore.load()
    let sameDevice = saved?.userId == session.userId && saved?.deviceId == session.deviceId
    let issuer = sameDevice ? saved?.authenticationIssuer : nil
    guard
      let stored = try? UserSessionMapper.storedSession(
        from: session, authenticationIssuer: issuer)
    else { return }
    _ = try? sessionStore.saveRefreshedTokens(stored)
  }
}

final class IgnoredRoomListLoading: RoomListLoadingStateListener {
  func onUpdate(state: RoomListLoadingState) {}
}

/// Passes the SDK's unknown-token report on. Only a hard logout counts: after a soft one the device still exists on
/// the server and the SDK renews the token.
private final class AuthErrorDelegate: ClientDelegate {
  private let onHardLogout: @Sendable () -> Void

  init(onHardLogout: @escaping @Sendable () -> Void) {
    self.onHardLogout = onHardLogout
  }

  func didReceiveAuthError(isSoftLogout: Bool) {
    if !isSoftLogout { onHardLogout() }
  }

  func onBackgroundTaskErrorReport(taskName: String, error: BackgroundTaskFailureReason) {}
}
