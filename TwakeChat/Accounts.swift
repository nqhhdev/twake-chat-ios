import AppShared
import DesignSystem
import Domain
import Foundation
import MatrixData
import Observation
import Room
import SwiftUI
import UserNotifications

@MainActor @Observable
final class AccountsCoordinator {
  enum Notice: Equatable {
    case alreadyAdded(String)
    case full
    case cacheNotCleared
    case callInProgress
    case meetingCallInProgress
    case signInAgain([String])
    case serverNotInformed

    var title: String {
      switch self {
      case .alreadyAdded, .full: String(localized: "Account not added")
      case .cacheNotCleared: String(localized: "Cache not cleared")
      case .callInProgress, .meetingCallInProgress: String(localized: "Call not started")
      case .signInAgain: String(localized: "You were signed out")
      case .serverNotInformed: String(localized: "Signed out")
      }
    }

    var message: String {
      switch self {
      case .alreadyAdded(let userId):
        String(localized: "\(userId) is already signed in on this device.")
      case .full: String(localized: "You can add up to \(AccountList.maximum) accounts.")
      case .cacheNotCleared:
        String(localized: "The cache could not be cleared completely. Please try again.")
      case .callInProgress: String(localized: "Hang up the current call, then call back.")
      case .meetingCallInProgress:
        String(localized: "Hang up the current call, then join the meeting.")
      case .signInAgain(let userIds):
        String(
          localized:
            "The messages of \(userIds.joined(separator: ", ")) are no longer on this device. Sign in again, then use your recovery key or another device to read older messages."
        )
      case .serverNotInformed:
        String(
          localized:
            "The server could not be told. This device may still be listed under your devices.")
      }
    }
  }

  typealias MakeRoot =
    @MainActor (AccountSlot, @escaping @Sendable (SessionChange) -> Void) -> RootCoordinator

  private(set) var root: RootCoordinator
  private(set) var rootSlot: AccountSlot
  private(set) var list: AccountList
  private(set) var adding: RootCoordinator?
  var notice: Notice? {
    didSet {
      if oldValue == .serverNotInformed, let notice, notice != .serverNotInformed {
        isServerNoticePending = true
      }
    }
  }
  @ObservationIgnored private var isServerNoticePending = false

  @ObservationIgnored private(set) var addingSlot: AccountSlot?
  @ObservationIgnored private let registry: AccountRegistry
  @ObservationIgnored private let makeRoot: MakeRoot
  @ObservationIgnored private let relay: SessionRelay
  @ObservationIgnored private let badges: AccountBadges?
  @ObservationIgnored private let setBadge: @MainActor (Int) async -> Void
  @ObservationIgnored private(set) var badgeClear: Task<Void, Never>?
  @ObservationIgnored let widgets: Widgets?
  @ObservationIgnored let chatIndex: ChatIndex?
  @ObservationIgnored private let calls: AccountCallAvailability?
  @ObservationIgnored private let scrollPlaces: ScrollPlaceStore?
  @ObservationIgnored private let callAvailability: (any CallAvailabilitySource)?
  @ObservationIgnored private let callDeclining: (any CallDeclining)?
  @ObservationIgnored private let inbox: SharedInbox?
  @ObservationIgnored private let missedCalls: (any MissedCallChecking)?
  @ObservationIgnored private let notifications: any MissedCallNotifications
  @ObservationIgnored private(set) var missedCallPost: Task<Void, Never>?
  @ObservationIgnored private(set) var callBackAfterUnlock: Task<Void, Never>?
  @ObservationIgnored private(set) var meetingJoinAfterUnlock: Task<Void, Never>?
  @ObservationIgnored private let meetingReminders: MeetingReminders?
  @ObservationIgnored private let openOutside: @MainActor (URL) -> Void
  @ObservationIgnored private var installChain: Task<Void, Never>?
  @ObservationIgnored private var offscreenDeclines: [AccountSlot: Task<Void, Never>] = [:]
  @ObservationIgnored private(set) var ringCheck: Task<Void, Never>?
  let callCenter: CallCenter
  @ObservationIgnored private let callSystem: CallKitReporter
  @ObservationIgnored private let clock: any Clock<Duration>
  @ObservationIgnored private(set) var joinExpiry: Task<Void, Never>?
  @ObservationIgnored private(set) var answering: Task<Void, Never>?
  @ObservationIgnored private(set) var webDataSweep: Task<Void, Never>?
  @ObservationIgnored private(set) var leftoverSweep: Task<Void, Never>?
  @ObservationIgnored private let removeWebData: @MainActor (UUID) async -> Void
  @ObservationIgnored private let stopRemoteNotifications: @MainActor (PushCenter) -> Void
  @ObservationIgnored private let isAccountListLost: Bool
  @ObservationIgnored private let messageTexts: MessageTextCache
  @ObservationIgnored private let background: any BackgroundAssertions
  @ObservationIgnored private let images: DecodedImageCache
  @ObservationIgnored private let recording: LogRecording?
  @ObservationIgnored private let restartLogs: @MainActor () -> Void

  init(
    registry: AccountRegistry, legacyUserId: String?, badges: AccountBadges? = nil,
    calls: AccountCallAvailability? = nil, scrollPlaces: ScrollPlaceStore? = nil,
    callAvailability: (any CallAvailabilitySource)? = nil,
    callDeclining: (any CallDeclining)? = nil, inbox: SharedInbox? = SharedInbox.inAppGroup(),
    missedCalls: (any MissedCallChecking)? = nil,
    notifications: any MissedCallNotifications = SystemDeliveredNotifications(),
    callCenter: CallCenter, callSystem: CallKitReporter,
    clock: any Clock<Duration> = ContinuousClock(),
    temporaryFiles: TemporaryFiles = TemporaryFiles(),
    storedWebData: @escaping @MainActor () async -> [UUID] = { await MeetWebData.stored() },
    removeWebData: @escaping @MainActor (UUID) async -> Void = { await MeetWebData.remove($0) },
    messageTexts: MessageTextCache = .shared, images: DecodedImageCache = .shared,
    background: any BackgroundAssertions = SystemBackgroundAssertions(),
    leftovers: LeftoverStoreSweep? = nil, meetingReminders: MeetingReminders? = nil,
    widgets: Widgets? = nil, chatIndex: ChatIndex? = nil, recording: LogRecording? = nil,
    restartLogs: @escaping @MainActor () -> Void = {
      MatrixPlatform.restartLogFiles()
      ProblemReportService.checkRecording()
    },
    openOutside: @escaping @MainActor (URL) -> Void = { UIApplication.shared.open($0) },
    stopRemoteNotifications: @escaping @MainActor (PushCenter) -> Void = {
      $0.stopRemoteNotifications()
    },
    setBadge: @escaping @MainActor (Int) async -> Void = {
      try? await UNUserNotificationCenter.current().setBadgeCount($0)
    },
    makeRoot: @escaping MakeRoot
  ) {
    self.recording = recording
    self.restartLogs = restartLogs
    self.setBadge = setBadge
    self.removeWebData = removeWebData
    self.meetingReminders = meetingReminders
    self.openOutside = openOutside
    self.stopRemoteNotifications = stopRemoteNotifications
    self.messageTexts = messageTexts
    self.background = background
    self.images = images
    let isAccountListLost = registry.isUnreadable
    self.isAccountListLost = isAccountListLost
    let storedList = registry.load()
    let list = registry.migrate(legacyUserId: legacyUserId)
    registry.excludeStoresFromBackup()
    ScratchStores.sweep()
    inbox?.excludeFromBackup()
    let slot = list.active?.slot ?? list.slotForSignIn()
    let relay = SessionRelay()
    self.registry = registry
    let claimingRoot: MakeRoot = { slot, onChange in
      leftovers?.claim(slot)
      let root = makeRoot(slot, onChange)
      root.meetingReminders = meetingReminders
      root.onServerNotInformed = { relay.target?.serverNotInformed() }
      return root
    }
    self.makeRoot = claimingRoot
    self.relay = relay
    self.badges = badges
    self.widgets = widgets
    self.chatIndex = chatIndex
    self.calls = calls
    self.scrollPlaces = scrollPlaces
    self.callAvailability = callAvailability
    self.callDeclining = callDeclining
    self.inbox = inbox
    self.missedCalls = missedCalls
    self.notifications = notifications
    self.callCenter = callCenter
    self.callSystem = callSystem
    self.clock = clock
    self.list = list
    if !isAccountListLost {
      try? temporaryFiles.sweep(knownSlots: Set(list.accounts.map(\.userId)))
    }
    rootSlot = slot
    root = claimingRoot(slot, relay.forward(slot))
    relay.target = self
    if !isAccountListLost, list.accounts.isEmpty {
      badges?.forget(.legacy)
      badgeClear = Task { await setBadge(0) }
    }
    keepSyncWhileCalling(root)
    callCenter.onCallEnded = { [weak self] in
      Task { await self?.root.lifecycle.settleSync() }
    }
    AppDelegate.push = root.push
    AppDelegate.accounts = self
    callSystem.onRinging = { [weak self] ring in
      Task { await self?.followIncoming(ring) }
    }
    callSystem.onIncomingEnded = { [weak self] ring, reason in
      self?.incomingEnded(ring, as: reason)
    }
    callSystem.onAnswerEnded = { [weak self] ring, end in
      self?.answerEnded(ring, as: end)
    }
    callSystem.onAnswer = { [weak self] ring in
      guard let self, let id = self.callSystem.pendingAnswer(roomId: ring.roomId) else { return }
      self.answering = Task { await self.join(ring, answered: id) }
    }
    callSystem.onDecline = { [weak self] ring in
      Task { await self?.decline(ring) }
    }
    root.shareSuggestions.accountUserId = activeUserId
    widgets?.refresh()
    chatIndex?.refresh()
    if storedList != nil { leftoverSweep = Task { await leftovers?.run() } }
    webDataSweep = Task { [weak self] in
      let stored = await storedWebData()
      await self?.removeOrphanedWebData(stored)
    }
  }

  private func removeOrphanedWebData(_ stored: [UUID]) async {
    guard !isAccountListLost, let known = registry.load() else { return }
    for identifier in MeetWebData.orphans(stored, signedInUserIds: known.accounts.map(\.userId)) {
      await removeWebData(identifier)
    }
  }

  private func keepSyncWhileCalling(_ root: RootCoordinator) {
    root.lifecycle.isSyncNeeded = { [weak callCenter, weak callSystem] in
      callCenter?.call != nil || callSystem?.isAwaitingAnswer == true
    }
  }

  private func serverNotInformed() {
    if notice == nil {
      notice = .serverNotInformed
    } else if notice != .serverNotInformed {
      isServerNoticePending = true
    }
  }

  func dismissNotice() {
    notice = nil
    guard isServerNoticePending else { return }
    isServerNoticePending = false
    Task { serverNotInformed() }
  }

  var canAddAccount: Bool { !list.isFull && adding == nil }

  var activeUserId: String? { list.account(slot: rootSlot)?.userId }

  func takeOpenPlace(for slot: AccountSlot) -> String? { scrollPlaces?.takeOpenPlace(for: slot) }

  func saveOpenPlace(_ place: String, for slot: AccountSlot) {
    scrollPlaces?.saveOpenPlace(place, for: slot)
  }

  func followIncoming(_ ring: CallRing) async {
    if let userId = ring.accountUserId, userId != activeUserId { return }
    let watched = root
    let hold = RingSyncHold(watched.lifecycle)
    let finished = background.begin("Watch ring") { await hold.release() }
    await watched.push.startSession?()
    await hold.take()
    await follow(ring, on: watched)
    await hold.release()
    finished()
  }

  private func follow(_ ring: CallRing, on watched: RootCoordinator) async {
    let userId = activeUserId
    guard callSystem.isRinging(ring), watched === root,
      let watch = await watched.roomCalls?.incomingRingSignals(
        roomId: ring.roomId, ringEventId: ring.eventId)
    else { return }
    guard callSystem.isRinging(ring), watched === root, userId == activeUserId else {
      watch.cancel()
      return
    }
    await callCenter.followIncomingRing(ring: ring, watch: watch, system: callSystem)
  }

  func switchTo(userId: String) async {
    guard let record = list.account(userId: userId), record.slot != rootSlot else { return }
    callCenter.stopIncomingRings()
    registry.update { $0.activate(userId: userId) }
    reloadList()
    await install(makeRoot(record.slot, relay.forward(record.slot)), slot: record.slot)
  }

  func handle(_ action: NotificationAction) async {
    if action.kind == .open, let ring = action.ring, ring.isRinging() {
      await answer(ring)
      return
    }
    if case .join(let link) = action.kind {
      await joinMeeting(action, link: link)
      return
    }
    if action.kind == .callBack {
      await callBack(action)
      return
    }
    if let userId = action.userId, userId != activeUserId, list.account(userId: userId) != nil {
      await switchTo(userId: userId)
    }
    await root.push.handle(action)
  }

  private func callBack(_ action: NotificationAction) async {
    guard let lock = root.appLock, lock.isLocked else { return await startCallBack(action) }
    lock.afterUnlock { [weak self] unlocked in
      guard unlocked else { return }
      self?.callBackAfterUnlock = Task { await self?.startCallBack(action) }
    }
  }

  private func joinMeeting(_ action: NotificationAction, link: URL) async {
    guard let lock = root.appLock, lock.isLocked else {
      return await startMeeting(action, link: link)
    }
    lock.afterUnlock { [weak self] unlocked in
      guard unlocked else { return }
      self?.meetingJoinAfterUnlock = Task { await self?.startMeeting(action, link: link) }
    }
  }

  private func startMeeting(_ action: NotificationAction, link: URL) async {
    guard let userId = action.userId, list.account(userId: userId) != nil else { return }
    if let call = callCenter.call, userId != activeUserId || call.url != link {
      callCenter.minimize()
      notice = .meetingCallInProgress
      return
    }
    if userId != activeUserId {
      await switchTo(userId: userId)
      guard userId == activeUserId else { return }
    }
    root.push.pendingRoomId = action.roomId
    await root.joinMeeting(
      roomId: action.roomId, link: link, title: action.title, in: callCenter,
      openOutside: openOutside)
  }

  func refreshMeetingReminders() async {
    await meetingReminders?.refresh()
  }

  private func startCallBack(_ action: NotificationAction) async {
    if let userId = action.userId, userId != activeUserId {
      guard list.account(userId: userId) != nil else { return }
      guard callCenter.call == nil else {
        callCenter.minimize()
        notice = .callInProgress
        return
      }
      await switchTo(userId: userId)
      guard userId == activeUserId else { return }
    }
    callCenter.requestCallBack(roomId: action.roomId, isVoice: action.isVoice)
    if !action.title.isEmpty { root.push.pendingRoomName = action.title }
    root.push.pendingRoomId = action.roomId
    joinExpiry?.cancel()
    joinExpiry = clock.after(CallKitReporter.answerTimeout) { [weak callCenter] in
      guard callCenter?.isCallBack(roomId: action.roomId) == true else { return }
      _ = callCenter?.takePendingJoin(roomId: action.roomId)
    }
  }

  func answer(_ ring: CallRing) async {
    await join(ring, answered: callSystem.pendingAnswer(roomId: ring.roomId))
  }

  private func isForSignedOutAccount(_ ring: CallRing) -> Bool {
    guard let userId = ring.accountUserId else { return false }
    return list.account(userId: userId) == nil
  }

  private func join(_ ring: CallRing, answered: UUID?) async {
    if isForSignedOutAccount(ring) {
      if let answered { callSystem.answerFailed(answered) }
      return
    }
    if let userId = ring.accountUserId, userId != activeUserId, list.account(userId: userId) != nil
    {
      await switchTo(userId: userId)
    }
    if let answered, callSystem.pendingAnswer(roomId: ring.roomId) != answered { return }
    callCenter.requestAnswer(
      roomId: ring.roomId, isVoice: ring.isKindKnown ? ring.isVoice : nil)
    if !ring.roomName.isEmpty { root.push.pendingRoomName = ring.roomName }
    root.push.pendingRoomId = ring.roomId
    joinExpiry?.cancel()
    guard answered == nil else { return }
    joinExpiry = clock.after(CallKitReporter.answerTimeout) { [weak self] in
      guard let self, callCenter.pendingJoinRoomId == ring.roomId else { return }
      callCenter.pendingJoinRoomId = nil
      callCenter.noteRing(ring, outcome: .missed)
    }
  }

  private func answerEnded(_ ring: CallRing, as end: CallAnswerEnd) {
    if callCenter.pendingJoinRoomId == ring.roomId,
      callSystem.pendingAnswer(roomId: ring.roomId) == nil
    {
      callCenter.pendingJoinRoomId = nil
    }
    Task { await root.lifecycle.settleSync() }
    if end == .expired { callCenter.noteRing(ring, outcome: .missed) }
  }

  func decline(_ ring: CallRing) async {
    if isForSignedOutAccount(ring) { return }
    let finished = background.begin("Decline call")
    defer { finished() }
    callCenter.noteRing(ring, outcome: .declined)
    await installsSettled()
    if let slot = offscreenSlot(of: ring), let callDeclining {
      await decline(ring, from: slot, with: callDeclining)
      return
    }
    await root.push.startSession?()
    await root.roomCalls?.decline(roomId: ring.roomId, notificationEventId: ring.eventId)
  }

  private func installsSettled() async {
    var settled: Task<Void, Never>?
    while let pending = installChain, pending != settled {
      settled = pending
      await pending.value
    }
  }

  private func offscreenSlot(of ring: CallRing) -> AccountSlot? {
    guard let userId = ring.accountUserId, userId != activeUserId else { return nil }
    return list.account(userId: userId)?.slot
  }

  private func decline(
    _ ring: CallRing, from slot: AccountSlot, with decliner: any CallDeclining
  ) async {
    let previous = offscreenDeclines[slot]
    let next = Task {
      await previous?.value
      await decliner.decline(roomId: ring.roomId, eventId: ring.eventId, accountSlot: slot.id)
    }
    offscreenDeclines[slot] = next
    await next.value
    if offscreenDeclines[slot] == next { offscreenDeclines[slot] = nil }
  }

  private func incomingEnded(_ ring: CallRing, as reason: CallRingEnd?) {
    let isNoted = callCenter.recentCalls().contains {
      $0.eventId == ring.eventId && $0.outcome == .missed
    }
    if reason == .unanswered || reason == .remoteEnded, !isNoted { postMissedCall(ring) }
    guard reason == .unanswered, let slot = offscreenSlot(of: ring), let callDeclining else {
      callCenter.ringEnded(ring, as: reason)
      return
    }
    callCenter.ringEnded(ring, as: nil)
    let finished = background.begin("Check ring")
    ringCheck = Task {
      let elsewhere = await callDeclining.endedElsewhere(
        roomId: ring.roomId, eventId: ring.eventId, accountSlot: slot.id)
      if !elsewhere { callCenter.noteRing(ring, outcome: .missed) }
      finished()
    }
  }

  private func postMissedCall(_ ring: CallRing) {
    guard let missedCalls, let userId = ring.accountUserId ?? activeUserId,
      let slot = list.account(userId: userId)?.slot
    else { return }
    let finished = background.begin("Missed call")
    missedCallPost = Task {
      defer { finished() }
      guard
        let start = await missedCalls.missedRingStart(
          roomId: ring.roomId, eventId: ring.eventId, accountSlot: slot.id),
        list.account(userId: userId) != nil, !hasJoined(roomId: ring.roomId, since: start)
      else { return }
      await NotificationCleanup.apply(.event(ring.eventId), to: notifications)
      try? await notifications.add(
        MissedCall.request(
          ring, userId: userId, accountLabel: list.notificationLabel(for: slot)))
    }
  }

  private func hasJoined(roomId: String, since start: Date) -> Bool {
    callCenter.isInCall(roomId: roomId)
      || callCenter.pendingJoinRoomId == roomId
      || callCenter.recentCalls().contains {
        $0.roomId == roomId && $0.outcome != .missed && $0.outcome != .declined
          && $0.endedAt >= start
      }
  }

  func refreshCallAvailability() async {
    guard let calls, let callAvailability else { return }
    await withTaskGroup { group in
      for account in list.accounts {
        group.addTask {
          (account, await callAvailability.availability(forUserId: account.userId))
        }
      }
      for await (account, value) in group
      where list.account(slot: account.slot)?.userId == account.userId {
        calls.recordKnown(value.knownAvailable, for: account.slot)
      }
    }
  }

  func open(_ link: WidgetLink, draft: String? = nil) async {
    guard list.account(userId: link.userId) != nil else { return }
    if link.userId != activeUserId {
      guard callCenter.call == nil else {
        callCenter.minimize()
        notice = .callInProgress
        return
      }
      await switchTo(userId: link.userId)
      guard link.userId == activeUserId else { return }
    }
    root.links.open(roomId: link.roomId, draft: draft)
  }

  func openShare() async {
    if let userId = inbox?.pending()?.accountUserId, userId != activeUserId,
      list.account(userId: userId) != nil
    {
      await switchTo(userId: userId)
    }
    root.shares.load()
  }

  func startAddingAccount() {
    guard canAddAccount else { return }
    let slot = list.slotForSignIn()
    addingSlot = slot
    adding = makeRoot(slot, relay.forward(slot))
  }

  func cancelAddingAccount() async {
    guard let adding, let slot = addingSlot else { return }
    self.adding = nil
    addingSlot = nil
    await adding.retire()
    if list.account(slot: slot) == nil {
      try? FileManager.default.removeItem(at: registry.storeDirectory(for: slot))
    }
  }

  func sessionChanged(_ change: SessionChange, in slot: AccountSlot) async {
    switch change {
    case .signedIn(let userId):
      let result = registry.update { $0.add(userId: userId, slot: slot) }
      reloadList()
      if slot == rootSlot {
        root.scrollMemory.reopen()
        messageTexts.open()
        images.open()
        root.shareSuggestions.accountUserId = activeUserId
      }
      guard slot == addingSlot, let added = adding else { return }
      adding = nil
      addingSlot = nil
      switch result {
      case .added:
        await install(added, slot: slot)
      case .alreadyAdded, .full:
        notice = result == .full ? .full : .alreadyAdded(userId)
        await added.discardSession()
        await added.retire()
      }
    case .signedOut(let userId):
      if slot == rootSlot {
        root.scrollMemory.forget()
        messageTexts.close()
        images.close()
        root.forgetActivity()
        callCenter.voicePlayer.stop()
        await callCenter.end()
        await root.messageIndex?.close()
      }
      let removed = registry.update { $0.remove(slot: slot) }
      badges?.forget(slot)
      calls?.forget(slot)
      scrollPlaces?.forget(slot)
      await widgets?.remove(slot)
      await chatIndex?.remove(slot)
      reloadList()
      if removed != nil, let badges { await setBadge(badges.total(for: list)) }
      if list.accounts.isEmpty {
        stopRemoteNotifications(root.push)
        recording?.stop()
        restartLogs()
      }
      if slot == rootSlot { callCenter.stopIncomingRings() }
      if list.account(userId: userId) == nil {
        PlayedVoiceDefaults.forget(userId: userId)
        await NotificationCleanup.apply(.account(userId), to: notifications)
        await meetingReminders?.forget(userId: userId)
        let identifier = MeetWebData.identifier(userId: userId)
        Task { await removeWebData(identifier) }
      }
      guard slot == rootSlot, let next = list.active, next.slot != slot else { return }
      await install(makeRoot(next.slot, relay.forward(next.slot)), slot: next.slot)
    case .storeMissing(let userId):
      var userIds: [String] = []
      if case .signInAgain(let known) = notice { userIds = known }
      if !userIds.contains(userId) { notice = .signInAgain(userIds + [userId]) }
    case .storeCleared(let failed):
      eraseLogs()
      if failed { notice = .cacheNotCleared }
      await widgets?.remove(slot)
      await chatIndex?.remove(slot)
      if let userId = list.account(slot: slot)?.userId {
        await meetingReminders?.forget(userId: userId)
      }
      if slot == rootSlot { await rebuild(slot) }
    }
  }

  private func eraseLogs() {
    guard let recording else { return }
    guard recording.isOn() else { return recording.stop() }
    recording.logs.removeAll()
    restartLogs()
  }

  private func rebuild(_ slot: AccountSlot) async {
    let fresh = makeRoot(slot, relay.forward(slot))
    fresh.unsavedRecoveryKey = root.unsavedRecoveryKey
    fresh.push.pendingRoomName = root.push.pendingRoomName
    fresh.push.pendingRoomId = root.push.pendingRoomId
    await install(fresh, slot: slot, endsCall: false)
    if fresh.lifecycle.isInBackground() { fresh.lifecycle.phaseChanged(to: .background) }
  }

  private func reloadList() {
    list = registry.load() ?? list
  }

  private func install(
    _ newRoot: RootCoordinator, slot: AccountSlot, endsCall: Bool = true
  ) async {
    if newRoot !== root { root.stopPersonCalls() }
    let previous = installChain
    let next = Task { @MainActor in
      await previous?.value
      await self.apply(newRoot, slot: slot, endsCall: endsCall)
    }
    installChain = next
    await next.value
  }

  private func apply(_ newRoot: RootCoordinator, slot: AccountSlot, endsCall: Bool) async {
    await offscreenDeclines[slot]?.value
    if endsCall { await callCenter.end() }
    let old = root
    guard old !== newRoot else { return }
    callCenter.voicePlayer.stop()
    let carriesShare = old.shares.pending != nil || old.shares.suggested != nil
    root = newRoot
    rootSlot = slot
    callCenter.stopIncomingRings()
    keepSyncWhileCalling(newRoot)
    AppDelegate.push = newRoot.push
    newRoot.shareSuggestions.accountUserId = activeUserId
    if carriesShare { newRoot.shares.load() }
    await old.retire()
    old.forgetActivity()
    messageTexts.removeAll()
    messageTexts.open()
    images.removeAll()
    images.open()
    for ring in callSystem.ringingRings {
      Task { await followIncoming(ring) }
    }
  }
}

@MainActor
final class SessionRelay {
  weak var target: AccountsCoordinator?

  nonisolated func forward(_ slot: AccountSlot) -> @Sendable (SessionChange) -> Void {
    { change in
      Task { @MainActor in await self.target?.sessionChanged(change, in: slot) }
    }
  }
}

struct AccountsView: View {
  let accounts: AccountsCoordinator
  @State private var restoration = SceneRestoration()

  var body: some View {
    RootView(coordinator: accounts.root)
      .modifier(ShakeToReport())
      .id(ObjectIdentifier(accounts.root))
      .environment(restoration)
      .lockWindow(accounts.root.appLock)
      .callWindow(accounts.callCenter)
      .environment(accounts)
      .environment(accounts.callCenter)
      .sheet(isPresented: isAdding) {
        if let adding = accounts.adding {
          RootView(coordinator: adding)
            .environment(accounts)
            .environment(accounts.callCenter)
            .overlay(alignment: .topTrailing) {
              Button("Cancel") { Task { await accounts.cancelAddingAccount() } }
                .padding()
            }
        }
      }
      .alert(accounts.notice?.title ?? "", isPresented: hasNotice) {
        Button("OK", role: .cancel) {}
      } message: {
        Text(accounts.notice?.message ?? "")
      }
  }

  private var isAdding: Binding<Bool> {
    Binding(
      get: { accounts.adding != nil },
      set: { if !$0 { Task { await accounts.cancelAddingAccount() } } })
  }

  private var hasNotice: Binding<Bool> {
    Binding(get: { accounts.notice != nil }, set: { if !$0 { accounts.dismissNotice() } })
  }
}

struct AccountSwitcherMenu: View {
  @Environment(AccountsCoordinator.self) private var accounts: AccountsCoordinator?

  var body: some View {
    if let accounts {
      Menu {
        ForEach(accounts.list.accounts) { account in
          Button {
            Task { await accounts.switchTo(userId: account.userId) }
          } label: {
            if account.userId == accounts.activeUserId {
              Label(account.userId, systemImage: "checkmark")
            } else {
              Text(account.userId)
            }
          }
        }
        Divider()
        Button {
          accounts.startAddingAccount()
        } label: {
          Label("Add account", systemImage: "person.badge.plus")
        }
        .disabled(!accounts.canAddAccount)
      } label: {
        Image(systemName: "person.crop.circle")
      }
      .accessibilityLabel("Accounts")
    }
  }
}

@MainActor
private final class RingSyncHold {
  private let lifecycle: AppLifecycle
  private var isTaken = false
  private var isReleased = false

  init(_ lifecycle: AppLifecycle) {
    self.lifecycle = lifecycle
  }

  func take() async {
    guard !isReleased else { return }
    isTaken = true
    await lifecycle.holdSync()
  }

  func release() async {
    guard !isReleased else { return }
    isReleased = true
    if isTaken { await lifecycle.releaseSync() }
  }
}
