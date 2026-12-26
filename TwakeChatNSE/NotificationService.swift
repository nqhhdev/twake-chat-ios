import AppShared
import CallKit
import Domain
import Foundation
import MatrixData
@preconcurrency import UserNotifications
import WidgetKit
import os

final class NotificationService: UNNotificationServiceExtension, @unchecked Sendable {
  private let lock = NSLock()
  private var deliver: ((UNNotificationContent) -> Void)?
  private var pending: UNMutableNotificationContent?
  private var work: Task<Void, Never>?
  private var recipient: (slot: AccountSlot, userId: String?)?
  private var isSilent = false

  override func didReceive(
    _ request: UNNotificationRequest,
    withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
  ) {
    guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else {
      contentHandler(request.content)
      return
    }
    let started = ContinuousClock.now
    let userInfo = request.content.userInfo
    let registry = AccountRegistry.inAppGroup()
    let stored = registry?.load()
    let accounts = stored ?? AccountList()
    guard
      let slot = accounts.slot(
        forPush: PushPayload.clientIdentifier(in: userInfo), hash: PusherProxy.clientIdentifier)
    else {
      contentHandler(UNMutableNotificationContent())
      return
    }
    let account = Self.account(accounts, slot: slot)
    if let gone = Self.goneContent(slot: slot, userId: account.userId, in: stored) {
      contentHandler(gone)
      return
    }
    let badge = Self.badge(PushPayload.unreadCount(in: userInfo), slot: slot, accounts: accounts)
    if let badge { content.badge = NSNumber(value: badge) }
    if let userId = account.userId { content.userInfo[PushPayload.userIdKey] = userId }
    let focus = FocusFilterStore.inAppGroup().data()
    let silent = FocusFilter.silences(
      userId: account.userId, isRing: false, stored: focus, accounts: accounts)
    lock.withLock {
      isSilent = silent
      deliver = contentHandler
      pending = content
      recipient = (slot, account.userId)
    }
    guard let roomId = PushPayload.roomId(in: userInfo),
      let eventId = PushPayload.eventId(in: userInfo),
      let registry, let repository = Self.makeRepository(registry: registry, slot: slot)
    else {
      if let removal = NotificationCleanup.removalWhenReadElsewhere(
        eventId: PushPayload.eventId(in: userInfo), roomId: PushPayload.roomId(in: userInfo),
        userId: account.userId, unreadCount: PushPayload.unreadCount(in: userInfo))
      {
        Task {
          await NotificationCleanup.apply(removal, to: SystemDeliveredNotifications())
          finish()
        }
      } else {
        finish()
      }
      return
    }
    content.threadIdentifier = roomId
    content.categoryIdentifier = PushPayload.messageCategory
    content.userInfo[PushPayload.roomIdKey] = roomId
    content.userInfo[PushPayload.eventIdKey] = eventId
    let task = Task {
      switch await repository.content(roomId: roomId, eventId: eventId) {
      case .show(let found):
        let ring = found.ring.map { $0.with(accountUserId: account.userId) }
        let handling = ring?.notificationHandling(
          callsAvailable: AccountCallAvailability.inAppGroup()?.isAvailable(for: slot))
        let ringing = handling?.ringsSystem == true
        let silences = FocusFilter.silences(
          userId: account.userId, isRing: handling?.passesFocus == true, stored: focus,
          accounts: accounts)
        lock.withLock { isSilent = silences }
        if let ring, ringing, await Self.reportRing(ring) {
          lock.withLock { pending = UNMutableNotificationContent() }
          break
        }
        await NotificationPictureDelivery.run(
          show: {
            let shown = lock.withLock { () -> UNMutableNotificationContent? in
              guard let pending else { return nil }
              Self.apply(found, label: account.label, to: pending)
              if let ring, ringing {
                pending.userInfo[CallRingPayload.userInfoKey] = ring.payload
              }
              return pending.mutableCopy() as? UNMutableNotificationContent
            }
            if !silences, let shown,
              let updated = await CommunicationNotification.content(
                shown,
                intent: CommunicationNotification.intent(
                  for: found, roomId: roomId, accountUserId: account.userId))
            {
              updated.userInfo[PushPayload.roomIdKey] = roomId
              updated.userInfo[PushPayload.eventIdKey] = eventId
              if let userId = account.userId { updated.userInfo[PushPayload.userIdKey] = userId }
              if let threadId = found.threadId {
                updated.userInfo[PushPayload.threadIdKey] = threadId
              }
              lock.withLock { if pending != nil { pending = updated } }
            }
          },
          picture: {
            ringing
              ? nil
              : await repository.picture(appLockIsOn: SharedAppLock.inAppGroup().isEnabled)
                .flatMap(SharedMediaDownload.inAppGroup().limit)
          },
          attach: { await attach($0, started: started) })
      case .hide(let clearance):
        let empty = UNMutableNotificationContent()
        if let badge { empty.badge = NSNumber(value: badge) }
        lock.withLock { pending = empty }
        if let removal = Self.removal(for: clearance, roomId: roomId, eventId: eventId) {
          await NotificationCleanup.apply(removal, to: SystemDeliveredNotifications())
        }
      case .generic:
        break
      }
      finish()
    }
    lock.withLock { work = task }
  }

  private func attach(_ request: URLRequest, started: ContinuousClock.Instant) async {
    typealias Loader = NotificationPictureLoader<ContinuousClock>
    let loader = Loader(downloader: URLSessionPictureDownloader(), clock: ContinuousClock())
    guard
      let file = await loader.load(
        request, appLockIsOn: SharedAppLock.inAppGroup().isEnabled,
        budgetLeft: Loader.extensionBudget - started.duration(to: .now)),
      let attachment = Loader.attach(
        file, { try UNNotificationAttachment(identifier: "picture", url: $0) })
    else { return }
    let attached = lock.withLock {
      guard let copy = pending?.mutableCopy() as? UNMutableNotificationContent else { return false }
      copy.attachments = [attachment]
      pending = copy
      return true
    }
    if !attached { try? FileManager.default.removeItem(at: file) }
  }

  private static func apply(
    _ found: NotificationContent, label: String?, to content: UNMutableNotificationContent
  ) {
    content.title = found.title
    content.subtitle = AccountLabel.subtitle(found.subtitle, account: label)
    content.body = found.body
    content.categoryIdentifier = found.isMessage ? PushPayload.messageCategory : ""
    if let threadId = found.threadId { content.userInfo[PushPayload.threadIdKey] = threadId }
  }

  private static func reportRing(_ ring: CallRing) async -> Bool {
    do {
      try await CXProvider.reportNewIncomingVoIPPushPayload(ring.payload)
      return true
    } catch {
      return false
    }
  }

  override func serviceExtensionTimeWillExpire() {
    lock.withLock { work }?.cancel()
    finish()
  }

  private func finish() {
    let (deliver, content, recipient) = lock.withLock {
      if isSilent, let pending {
        pending.interruptionLevel = .passive
        pending.sound = nil
      }
      defer {
        self.deliver = nil
        self.pending = nil
      }
      return (self.deliver, self.pending, self.recipient)
    }
    ProcessMemory.logPeak()
    guard let deliver, let content else { return }
    let gone = recipient.flatMap {
      Self.goneContent(
        slot: $0.slot, userId: $0.userId, in: AccountRegistry.inAppGroup()?.load())
    }
    deliver(gone ?? content)
  }

  private static func goneContent(
    slot: AccountSlot, userId: String?, in list: AccountList?
  ) -> UNNotificationContent? {
    guard let badge = AccountBadges.inAppGroup()?.totalIfGone(slot, userId: userId, in: list)
    else { return nil }
    let empty = UNMutableNotificationContent()
    empty.badge = NSNumber(value: badge)
    return empty
  }

  private static func account(_ accounts: AccountList, slot: AccountSlot) -> (
    userId: String?, label: String?
  ) {
    (accounts.account(slot: slot)?.userId, accounts.notificationLabel(for: slot))
  }

  private static func badge(_ unreadCount: Int?, slot: AccountSlot, accounts: AccountList) -> Int? {
    guard let unreadCount else { return nil }
    guard let badges = AccountBadges.inAppGroup() else { return unreadCount }
    WidgetBadgeReload { WidgetCenter.shared.reloadAllTimelines() }
      .record(unreadCount, for: slot, in: badges)
    return badges.total(for: accounts, including: slot)
  }

  private static func removal(
    for clearance: NotificationClearance, roomId: String, eventId: String
  ) -> NotificationRemoval? {
    switch clearance {
    case .none: nil
    case .pushedEvent: .event(eventId)
    case .event(let id): .event(id.isEmpty ? eventId : id)
    case .room: .room(roomId)
    }
  }

  private static let repositories = NotificationRepositories()

  private static func makeRepository(registry: AccountRegistry, slot: AccountSlot)
    -> NotificationContentProxy?
  {
    NotificationProcess.prepare()
    guard
      let accessGroup = Bundle.main.object(forInfoDictionaryKey: "KeychainAccessGroup") as? String
    else { return nil }
    let authentication = repositories.repository(for: slot.keychainAccount) {
      MatrixAuthenticationRepository(
        storeDirectory: registry.storeDirectory(for: slot),
        sessionStore: KeychainSessionStore(
          service: "app.twake.ios.chat", accessGroup: accessGroup, account: slot.keychainAccount),
        lockHolderName: "nse")
    }
    return NotificationContentProxy(authentication: authentication)
  }
}

private struct SystemDeliveredNotifications: DeliveredNotifications {
  func delivered() async -> [ShownNotification] {
    await UNUserNotificationCenter.current().deliveredNotifications().map {
      ShownNotification(
        identifier: $0.request.identifier,
        threadIdentifier: $0.request.content.threadIdentifier,
        userInfo: $0.request.content.userInfo)
    }
  }

  func remove(identifiers: [String]) async {
    UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
  }
}
