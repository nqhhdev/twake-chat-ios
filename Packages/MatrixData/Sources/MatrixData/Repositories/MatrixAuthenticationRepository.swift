import AppShared
import Domain
import Foundation
import MatrixRustSDK
import os

public actor MatrixAuthenticationRepository: AuthenticationRepository {
  private let storeDirectory: URL
  private let sessionStore: KeychainSessionStore
  private let lockHolderName: String
  private let initialDeviceName: String
  private let discovery: HomeserverDiscovery
  private var proxy: ClientProxy? {
    didSet {
      syncForwarding?.cancel()
      syncForwarding = nil
      sendWatch?.cancel()
      sendWatch = nil
      sends.forgetQueue()
      guard let proxy else { return }
      if lockHolderName == "app" { Task { await watchSends(of: proxy) } }
      signedInWaiters.publish(proxy)
      proxy.onSessionExpired { [weak self, weak proxy] in
        Task { await self?.sessionExpired(on: proxy) }
      }
      let states = proxy.syncStates
      let broadcast = syncStates
      syncForwarding = Task {
        for await state in states {
          broadcast.send(state)
        }
      }
    }
  }
  private var syncForwarding: Task<Void, Never>?
  private var sendWatch: TaskHandle?
  var isWatchingSends: Bool { sendWatch != nil }
  public nonisolated let syncStates = SyncStateBroadcast()
  private var isLoggingOut = false
  private var isClosed = false
  private let expirations = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
  private let signsOutWithoutStore: Bool
  private let listedUserId: @Sendable () -> String?
  private var missingStoreSignOut: Task<Void, Never>?
  private var hasReportedSignOut = false
  private let signOutMarks: SignOutMarks
  private var pendingSSO: PendingSSOLogin?
  private var isSigningIn = false
  private let onSessionChange: @Sendable (SessionChange) -> Void
  private let temporaryFiles: TemporaryFiles
  public nonisolated let outgoingDirectory: URL
  private let restoreClient: @Sendable (StoredSession) async throws -> ClientProxy
  private var restoreInFlight: Task<ClientProxy, any Error>?
  private let rediscovery: SlidingSyncRediscovery
  private var restoreGeneration = 0
  private(set) var sendQueueEnableCount = 0
  private let background: (any BackgroundAssertions)?
  private let retireLimit: Duration
  private let retireClock: any Clock<Duration>
  private let logoutAnswerLimit: Duration
  private let serverLogoutLimit: Duration
  nonisolated let requestTimeout: Duration?
  nonisolated let syncStopLimit: Duration
  nonisolated let roomSnapshotLimit: Duration
  private let removeStore: @Sendable (URL) throws -> Void
  private static let storeRemovalAttempts = 3
  private static let storeRemovalPause = Duration.milliseconds(200)
  let retentionSettings: MediaRetentionSettings
  nonisolated let sends = SendRegister()
  nonisolated let sharingLoader = ActivitySharingLoader()
  private var isClearing = false
  let applyMediaPolicy: MediaPolicyApplier
  var appliesMediaRetention: Bool { lockHolderName == "app" }

  public init(
    storeDirectory: URL, sessionStore: KeychainSessionStore, lockHolderName: String = "app",
    initialDeviceName: String = "Twake Chat iOS",
    discovery: HomeserverDiscovery = HomeserverDiscovery(),
    signsOutWithoutStore: Bool = false,
    onSessionChange: @escaping @Sendable (SessionChange) -> Void = { _ in },
    temporaryFiles: TemporaryFiles = TemporaryFiles(),
    outgoingDirectory: URL = OutgoingFiles.directory(for: "default"),
    background: (any BackgroundAssertions)? = nil, retireLimit: Duration = .seconds(30),
    preferences: UserDefaults = .standard,
    listedUserId: @escaping @Sendable () -> String? = { nil }
  ) {
    self.init(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: lockHolderName,
      initialDeviceName: initialDeviceName, discovery: discovery,
      signsOutWithoutStore: signsOutWithoutStore, onSessionChange: onSessionChange,
      temporaryFiles: temporaryFiles, outgoingDirectory: outgoingDirectory,
      background: background, retireLimit: retireLimit, preferences: preferences,
      listedUserId: listedUserId, serverVersions: SlidingSyncRediscovery.serverVersions,
      restoreClient: nil)
  }

  init(
    storeDirectory: URL, sessionStore: KeychainSessionStore, lockHolderName: String = "app",
    initialDeviceName: String = "Twake Chat iOS",
    discovery: HomeserverDiscovery = HomeserverDiscovery(),
    signsOutWithoutStore: Bool = false,
    onSessionChange: @escaping @Sendable (SessionChange) -> Void = { _ in },
    temporaryFiles: TemporaryFiles = TemporaryFiles(),
    outgoingDirectory: URL = OutgoingFiles.directory(for: "default"),
    background: (any BackgroundAssertions)? = nil, retireLimit: Duration = .seconds(30),
    preferences: UserDefaults = .standard,
    listedUserId: @escaping @Sendable () -> String? = { nil },
    applyMediaPolicy: @escaping MediaPolicyApplier = MatrixAuthenticationRepository.applyToClient,
    retireClock: any Clock<Duration> = ContinuousClock(),
    logoutAnswerLimit: Duration = ClientProxy.logoutAnswerLimit,
    serverLogoutLimit: Duration = .seconds(5),
    requestTimeout: Duration? = nil,
    syncStopLimit: Duration = ClientProxy.syncStopLimit,
    roomSnapshotLimit: Duration = RoomLeaving.snapshotLimit,
    removeStore: @escaping @Sendable (URL) throws -> Void = {
      try FileManager.default.removeItem(at: $0)
    },
    serverVersions: @escaping @Sendable (URL) async -> Data? = { _ in nil },
    restoreClient: (@Sendable (StoredSession) async throws -> ClientProxy)?
  ) {
    self.onSessionChange = onSessionChange
    self.signsOutWithoutStore = signsOutWithoutStore
    self.listedUserId = listedUserId
    self.discovery = discovery
    self.storeDirectory = storeDirectory
    self.sessionStore = sessionStore
    self.lockHolderName = lockHolderName
    self.initialDeviceName = initialDeviceName
    self.temporaryFiles = temporaryFiles
    self.outgoingDirectory = outgoingDirectory
    self.background = background
    self.retireLimit = retireLimit
    self.retireClock = retireClock
    self.logoutAnswerLimit = logoutAnswerLimit
    self.serverLogoutLimit = serverLogoutLimit
    self.requestTimeout = requestTimeout
    self.syncStopLimit = syncStopLimit
    self.roomSnapshotLimit = roomSnapshotLimit
    self.removeStore = removeStore
    retentionSettings = MediaRetentionSettings(defaults: preferences)
    signOutMarks = SignOutMarks(defaults: preferences, slot: sessionStore.account)
    self.applyMediaPolicy = applyMediaPolicy
    let rediscovery = SlidingSyncRediscovery(
      storeDirectory: storeDirectory, fetch: serverVersions)
    self.rediscovery = rediscovery
    self.restoreClient =
      restoreClient
      ?? { stored in
        try await ClientProxy.restore(
          session: UserSessionMapper.sdkSession(from: rediscovery.applied(to: stored)),
          storeDirectory: storeDirectory,
          sessionStore: sessionStore, lockHolderName: lockHolderName,
          requestTimeout: requestTimeout)
      }
  }

  public var clientProxy: ClientProxy? { proxy }

  private var signedInWaiters = ValueWaiters<ClientProxy>()

  func signedInClients() -> AsyncStream<ClientProxy> {
    signedInWaiters.values(current: proxy)
  }

  nonisolated var messageIndexURL: URL {
    storeDirectory.appending(path: "message-index.sqlite3", directoryHint: .notDirectory)
  }

  public func loginOptions(server: String) async throws(AuthenticationError)
    -> HomeserverLoginOptions
  {
    try await discovery.loginOptions(server: server)
  }

  public func login(
    homeserver: URL, username: String, password: String
  ) async throws(AuthenticationError) -> UserSession {
    await RetiringClients.end(at: storeDirectory)
    try beginSignIn()
    defer { isSigningIn = false }
    do {
      let (proxy, session) = try await ClientProxy.login(
        homeserver: homeserver, username: username, password: password,
        initialDeviceName: initialDeviceName, storeDirectory: storeDirectory,
        sessionStore: sessionStore, lockHolderName: lockHolderName,
        requestTimeout: requestTimeout)
      let signedIn = try finishSignIn(proxy: proxy, session: session)
      await applyStoredMediaRetention(to: proxy)
      return signedIn
    } catch {
      throw UserSessionMapper.authenticationError(from: error)
    }
  }

  public func startSSOLogin(
    homeserver: URL, identityProviderId: String?, redirectURL: URL
  ) async throws(AuthenticationError) -> URL {
    pendingSSO = nil
    await RetiringClients.end(at: storeDirectory)
    try beginSignIn()
    defer { isSigningIn = false }
    do {
      let pending = try await ClientProxy.startSSO(
        homeserver: homeserver, identityProviderId: identityProviderId, redirectURL: redirectURL,
        storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: lockHolderName,
        requestTimeout: requestTimeout)
      guard let url = pending.url else { throw AuthenticationError.unknown }
      pendingSSO = pending
      return url
    } catch {
      throw UserSessionMapper.authenticationError(from: error)
    }
  }

  public func finishSSOLogin(callbackURL: URL) async throws(AuthenticationError) -> UserSession {
    guard let pending = pendingSSO, !isSigningIn, proxy == nil else { throw .unknown }
    guard Self.loginToken(in: callbackURL) != nil else { throw .invalidCredentials }
    isSigningIn = true
    defer { isSigningIn = false }
    do {
      let (proxy, session) = try await ClientProxy.finishSSO(pending, callbackURL: callbackURL)
      pendingSSO = nil
      let issuer = await discovery.authenticationIssuer(
        homeserver: try UserSessionMapper.userSession(from: session).homeserverURL)
      let signedIn = try finishSignIn(
        proxy: proxy, session: session, authenticationIssuer: issuer)
      await applyStoredMediaRetention(to: proxy)
      return signedIn
    } catch {
      throw UserSessionMapper.authenticationError(from: error)
    }
  }

  public func cancelSSOLogin() async {
    pendingSSO = nil
  }

  static func loginToken(in callbackURL: URL) -> String? {
    URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems?
      .first { $0.name == "loginToken" }?.value.flatMap { $0.isEmpty ? nil : $0 }
  }

  private func beginSignIn() throws(AuthenticationError) {
    guard !isSigningIn, proxy == nil else { throw .unknown }
    do {
      guard try sessionStore.load() == nil else { throw AuthenticationError.unknown }
      try removeStoreDirectory()
    } catch {
      throw UserSessionMapper.authenticationError(from: error)
    }
    isSigningIn = true
  }

  private func finishSignIn(proxy: ClientProxy, session: Session, authenticationIssuer: URL? = nil)
    throws -> UserSession
  {
    let stored = try UserSessionMapper.storedSession(
      from: session, authenticationIssuer: authenticationIssuer)
    try sessionStore.save(stored)
    signOutMarks.remove(userId: stored.userId)
    hasReportedSignOut = false
    self.proxy = proxy
    OutgoingFiles.open(outgoingDirectory)
    onSessionChange(.signedIn(userId: stored.userId))
    return try UserSessionMapper.userSession(
      from: session, authenticationIssuer: authenticationIssuer)
  }

  public func restoreSession() async throws(AuthenticationError) -> UserSession? {
    do {
      guard !isClosed else { throw AuthenticationError.unknown }
      if let missingStoreSignOut {
        await missingStoreSignOut.value
        return nil
      }
      guard let stored = try sessionStore.load() else {
        forgetAccountWithoutStore()
        await removeLeftoverStore()
        return nil
      }
      guard !isLoggingOut else { throw AuthenticationError.unknown }
      if proxy != nil { return UserSessionMapper.userSession(from: stored) }
      if lockHolderName == "nse", StorePresence.of(storeDirectory) != .present { return nil }
      if signsOutWithoutStore, StorePresence.of(storeDirectory) == .missing {
        await signOutWithoutStore(stored)
        return nil
      }
      let generation = restoreGeneration
      let client = try await restoredClient(for: stored)
      guard restoreGeneration == generation, !isLoggingOut else {
        throw AuthenticationError.unknown
      }
      if proxy !== client {
        signOutMarks.remove(userId: stored.userId)
        proxy = client
        if lockHolderName == "app" {
          Task { [rediscovery] in await rediscovery.run(for: stored) }
        }
        if ClientProxy.sendsQueuedMessages(lockHolderName) {
          OutgoingFiles.open(outgoingDirectory)
          sendQueueEnableCount += 1
          await client.enableSendQueues()
          await applyStoredMediaRetention(to: client)
        }
      }
      return UserSessionMapper.userSession(from: stored)
    } catch {
      throw UserSessionMapper.authenticationError(from: error)
    }
  }

  private func signOutWithoutStore(_ stored: StoredSession) async {
    if !signOutMarks.contains(userId: stored.userId, deviceId: stored.deviceId) {
      onSessionChange(.storeMissing(userId: stored.userId))
    }
    let signOut = Task { _ = try? await logout() }
    missingStoreSignOut = signOut
    await signOut.value
    missingStoreSignOut = nil
  }

  private func forgetAccountWithoutStore() {
    guard signsOutWithoutStore, !hasReportedSignOut, proxy == nil, !isSigningIn,
      pendingSSO == nil, !isLoggingOut, StorePresence.of(storeDirectory) == .missing,
      let userId = listedUserId()
    else { return }
    hasReportedSignOut = true
    if !signOutMarks.containsSession(ofUser: userId) {
      onSessionChange(.storeMissing(userId: userId))
    }
    onSessionChange(.signedOut(userId: userId))
  }

  private func markSignOut(of stored: StoredSession) {
    signOutMarks.insert(userId: stored.userId, deviceId: stored.deviceId)
  }

  public func close() async {
    isClosed = true
    clearRestoreInFlight()
    let closing = proxy
    proxy = nil
    expirations.continuation.finish()
    guard let closing else { return }
    await closing.stopSync()
    let sends = sends
    guard await closing.hasPendingWork() || sends.active > 0 else { return await closing.close() }
    let store = storeDirectory
    let limit = retireLimit
    let clock = retireClock
    let finished = await background?.begin("Send before closing") {
      await RetiringClients.end(at: store)
    }
    let waiting = Task {
      _ = await clock.whenReady(within: limit) {
        await closing.hasPendingWork() || sends.active > 0 ? nil : true
      }
      await closing.close()
      await finished?()
    }
    RetiringClients.add(waiting, at: store)
  }

  public func unsentWork() async -> UnsentWork? {
    let work = await proxy?.unsentWork(threadDrafts: threadDrafts.all())
    return work.map {
      UnsentWork(messages: $0.messages, drafts: $0.drafts, sending: sends.active)
    }
  }

  public func isOffline() async -> Bool {
    await proxy?.isOffline() ?? false
  }

  private func watchSends(of watched: ClientProxy) async {
    guard let handle = await watched.watchSends(into: sends) else { return }
    guard watched === proxy, sendWatch == nil else { return handle.cancel() }
    sendWatch = handle
  }

  public func clearCache(
    unless isInCall: @escaping @Sendable () async -> Bool = { false }
  ) async throws(SettingsError) {
    try await clearCache(unless: isInCall, stopLimit: syncStopLimit, delayingStop: {})
  }

  func clearCache(
    unless isInCall: @escaping @Sendable () async -> Bool, stopLimit: Duration,
    delayingStop: @escaping @Sendable () async -> Void
  ) async throws(SettingsError) {
    guard !isClosed, !isClearing, !isLoggingOut, let clearing = proxy else {
      throw .notSignedIn
    }
    isClearing = true
    defer { isClearing = false }
    if await isInCall() { throw .inCall }
    guard await clearing.pauseSync(within: stopLimit, delayedBy: delayingStop) else {
      await clearing.resumeSync()
      throw .syncStillRunning
    }
    if await isInCall() {
      await clearing.resumeSync()
      throw .inCall
    }
    guard !isClosed, !isLoggingOut, proxy === clearing else { throw .notSignedIn }
    isClosed = true
    clearRestoreInFlight()
    proxy = nil
    expirations.continuation.finish()
    let finished = await background?.begin("Clear cache")
    let rememberedRules = gifRules
    let work = Task {
      rememberedRules.forget()
      var cleared = true
      do {
        try await clearing.clearCaches()
      } catch {
        DebugLog.failure("clearCaches", error)
        cleared = false
      }
      await clearing.close()
      return cleared
    }
    RetiringClients.add(Task { _ = await work.value }, at: storeDirectory)
    let cleared = await work.value
    await finished?()
    onSessionChange(.storeCleared(failed: !cleared))
    if !cleared { throw .requestFailed }
  }

  public func peekStoredSession() async -> UserSession? {
    (try? sessionStore.load()).map(UserSessionMapper.userSession(from:))
  }

  public func logout() async throws(AuthenticationError) {
    try await logout(stopLimit: syncStopLimit, delayingStop: {})
  }

  public func logoutWithoutSavingKeys() async throws(AuthenticationError) {
    try await logout(
      savingKeys: false, stopLimit: syncStopLimit, delayingStop: {})
  }

  public func saveMessageKeys() async -> Bool {
    if proxy == nil {
      do {
        guard try sessionStore.load() != nil, StorePresence.of(storeDirectory) != .missing else {
          return true
        }
        _ = try await restoreSession()
      } catch {
        DebugLog.failure("saveMessageKeys", error)
        return false
      }
    }
    return await proxy?.saveRoomKeys() ?? true
  }

  func logout(
    savingKeys: Bool = true,
    stopLimit: Duration,
    finalStopLimit: Duration? = nil,
    delayingStop: @escaping @Sendable () async -> Void
  ) async throws(AuthenticationError) {
    isLoggingOut = true
    defer { isLoggingOut = false }
    clearRestoreInFlight()
    let signedOut = try? sessionStore.load()
    let signedOutUserId = signedOut?.userId
    if missingStoreSignOut == nil, let signedOut { markSignOut(of: signedOut) }
    var serverError: (any Error)?
    do {
      try await logOutOfServer(
        savingKeys: savingKeys, stopLimit: stopLimit,
        finalStopLimit: finalStopLimit ?? syncStopLimit, delayingStop: delayingStop)
    } catch {
      serverError = error
    }
    proxy = nil
    clearRestoreInFlight()
    await RetiringClients.end(at: storeDirectory)
    var localError: (any Error)?
    do {
      try await removeStoreDirectoryRetrying()
    } catch {
      localError = error
    }
    OutgoingFiles.close(outgoingDirectory)
    if let signedOutUserId {
      try? temporaryFiles.removeAll(for: signedOutUserId)
      retentionSettings.forget(signedOutUserId)
    }
    do {
      try sessionStore.delete()
      if let signedOut {
        markSignOut(of: signedOut)
        hasReportedSignOut = true
        onSessionChange(.signedOut(userId: signedOut.userId))
      }
    } catch {
      localError = localError ?? error
    }
    if let localError { throw UserSessionMapper.authenticationError(from: localError) }
    if serverError != nil { throw .serverNotInformed }
  }

  private func logOutOfServer(
    savingKeys: Bool, stopLimit: Duration, finalStopLimit: Duration,
    delayingStop: @escaping @Sendable () async -> Void
  ) async throws {
    var client = proxy
    if client == nil, let stored = try sessionStore.load() {
      if signsOutWithoutStore, StorePresence.of(storeDirectory) == .missing {
        return await logOutInScratchStore(
          stored, stopLimit: stopLimit, finalStopLimit: finalStopLimit, delayingStop: delayingStop)
      }
      client = try await restoredClient(for: stored)
    }
    try await client?.logout(
      savingKeys: savingKeys, stopLimit: stopLimit, finalStopLimit: finalStopLimit,
      answerLimit: logoutAnswerLimit,
      answerClock: retireClock, delayingStop: delayingStop)
  }

  private func logOutInScratchStore(
    _ stored: StoredSession, stopLimit: Duration, finalStopLimit: Duration,
    delayingStop: @escaping @Sendable () async -> Void
  ) async {
    let sessionStore = sessionStore
    let lockHolderName = lockHolderName
    let answerLimit = logoutAnswerLimit
    let answerClock = retireClock
    let requestTimeout = requestTimeout
    let isDone = OSAllocatedUnfairLock(initialState: false)
    Task {
      let scratch = ScratchStores.claim()
      do {
        let client = try await ClientProxy.restore(
          session: UserSessionMapper.sdkSession(from: stored), storeDirectory: scratch,
          sessionStore: sessionStore, lockHolderName: lockHolderName,
          requestTimeout: requestTimeout)
        try await client.logout(
          stopLimit: stopLimit, finalStopLimit: finalStopLimit, answerLimit: answerLimit,
          answerClock: answerClock, delayingStop: delayingStop)
        await client.close()
      } catch {
        DebugLog.failure("logOutWithoutStore", error)
      }
      ScratchStores.release(scratch)
      isDone.withLock { $0 = true }
    }
    _ = await retireClock.whenReady(within: serverLogoutLimit) {
      isDone.withLock { $0 } ? true : nil
    }
  }

  private func restoredClient(for stored: StoredSession) async throws -> ClientProxy {
    if let proxy { return proxy }
    if let restoreInFlight { return try await restoreInFlight.value }
    let generation = restoreGeneration
    let restoreClient = restoreClient
    let store = storeDirectory
    let task = Task {
      await RetiringClients.end(at: store)
      return try await restoreClient(stored)
    }
    restoreInFlight = task
    do {
      return try await task.value
    } catch {
      if restoreGeneration == generation { restoreInFlight = nil }
      throw error
    }
  }

  private func clearRestoreInFlight() {
    restoreGeneration += 1
    restoreInFlight?.cancel()
    restoreInFlight = nil
  }

  private func sessionExpired(on reporter: ClientProxy?) {
    guard let reporter, reporter === proxy, !isLoggingOut else { return }
    expirations.continuation.yield()
  }

  private func removeStoreDirectory() throws {
    if FileManager.default.fileExists(atPath: storeDirectory.path(percentEncoded: false)) {
      do {
        try removeStore(storeDirectory)
      } catch {
        let failure = error as NSError
        DebugLog.failure("removeStore", NSError(domain: failure.domain, code: failure.code))
        throw error
      }
    }
  }

  private func removeStoreDirectoryRetrying() async throws {
    for _ in 1..<Self.storeRemovalAttempts {
      do {
        return try removeStoreDirectory()
      } catch {
        try? await Task.sleep(for: Self.storeRemovalPause)
      }
    }
    try removeStoreDirectory()
  }

  private func removeLeftoverStore() async {
    guard lockHolderName == "app" else { return }
    await RetiringClients.end(at: storeDirectory)
    removeStoreIfSignedOut()
  }

  @discardableResult
  func removeStoreIfSignedOut() -> Bool {
    guard proxy == nil, !isSigningIn, pendingSSO == nil, !isLoggingOut else { return false }
    do {
      guard try sessionStore.load() == nil else { return false }
      try removeStoreDirectory()
      return true
    } catch {
      return false
    }
  }
}

extension MatrixAuthenticationRepository: SessionExpiry {
  public func sessionExpirations() async -> AsyncStream<Void> {
    expirations.stream
  }
}

extension MatrixAuthenticationRepository: SyncLifecycle {
  public func pauseSync() async {
    await proxy?.pauseSync()
  }

  public func resumeSync() async {
    await proxy?.resumeSync()
  }

  public func setSendQueueForeground(_ active: Bool) async {
    proxy?.setSendQueueForeground(active)
  }

  public func pendingSendCounts() async -> AsyncStream<Int> {
    sends.changes()
  }
}

public enum SessionChange: Sendable, Equatable {
  case signedIn(userId: String)
  case signedOut(userId: String)
  case storeCleared(failed: Bool)
  case storeMissing(userId: String)
}
