import AppShared
import Domain
import Observation
import PushKit
import Room
import SwiftUI
import UIKit
import UserNotifications

@MainActor @Observable
final class PushCenter {
  var pendingRoomId: String?
  var pendingRoomName: String?
  var pendingThreadId: String?
  var pendingDraftUserId: String?
  var pendingCall: PersonCall?
  @ObservationIgnored var openRoomId: String? {
    didSet { if let openRoomId { clearNotifications(roomId: openRoomId) } }
  }
  @ObservationIgnored private var didRegister = false
  @ObservationIgnored private var deviceToken: Data?
  private(set) var isAllowed: Bool?

  @ObservationIgnored private let repository: (any PushRepository)?
  @ObservationIgnored private let actions: (any NotificationActionRepository)?
  @ObservationIgnored var startSession: (@MainActor () async -> Void)?
  @ObservationIgnored var roomLeft: (@MainActor (String) -> Void)?
  @ObservationIgnored private let replyFailed: @MainActor (NotificationAction) async -> Void
  @ObservationIgnored private let replyRefused: @MainActor (NotificationAction) async -> Void
  @ObservationIgnored private let requestAuthorization: @MainActor () async -> Bool
  @ObservationIgnored private let registerForRemoteNotifications: @MainActor () -> Void
  @ObservationIgnored private let unregisterForRemoteNotifications: @MainActor () -> Void

  init(
    repository: (any PushRepository)?,
    actions: (any NotificationActionRepository)? = nil,
    replyFailed: @escaping @MainActor (NotificationAction) async -> Void = {
      await NotificationAction.postReplyFailure($0)
    },
    replyRefused: @escaping @MainActor (NotificationAction) async -> Void = {
      await NotificationAction.postReplyRefusal($0)
    },
    requestAuthorization: @escaping @MainActor () async -> Bool = {
      (try? await UNUserNotificationCenter.current().requestAuthorization(options: [
        .alert, .badge, .sound,
      ])) ?? false
    },
    registerForRemoteNotifications: @escaping @MainActor () -> Void = {
      UIApplication.shared.registerForRemoteNotifications()
    },
    unregisterForRemoteNotifications: @escaping @MainActor () -> Void = {
      UIApplication.shared.unregisterForRemoteNotifications()
    }
  ) {
    self.repository = repository
    self.actions = actions
    self.replyFailed = replyFailed
    self.replyRefused = replyRefused
    self.requestAuthorization = requestAuthorization
    self.registerForRemoteNotifications = registerForRemoteNotifications
    self.unregisterForRemoteNotifications = unregisterForRemoteNotifications
  }

  func start() async {
    guard repository != nil else { return }
    let allowed = await requestAuthorization()
    isAllowed = allowed
    if allowed {
      didRegister = true
      registerForRemoteNotifications()
    }
  }

  func refreshToken() async {
    guard repository != nil, didRegister else { return }
    registerForRemoteNotifications()
  }

  func registerAgain() async {
    guard let deviceToken else { return await refreshToken() }
    await didReceive(deviceToken: deviceToken)
  }

  func stopRemoteNotifications() {
    didRegister = false
    deviceToken = nil
    unregisterForRemoteNotifications()
  }

  func clearNotifications(roomId: String) {
    Task { await NotificationCleanup.apply(.room(roomId), to: SystemDeliveredNotifications()) }
  }

  func showsBanner(forRoom roomId: String?) -> Bool {
    roomId == nil || roomId != openRoomId
  }

  func didReceive(deviceToken: Data) async {
    self.deviceToken = deviceToken
    try? await repository?.register(
      deviceToken: deviceToken, isProduction: ApnsEnvironment.isProduction())
  }

  func stop() async {
    await repository?.unregister()
  }

  func handle(_ action: NotificationAction) async {
    switch action.kind {
    case .callBack, .join:
      break
    case .open:
      pendingThreadId = action.threadId
      if !action.title.isEmpty { pendingRoomName = action.title }
      pendingRoomId = action.roomId
    case .reply(let text):
      await startSession?()
      do {
        guard let actions else { throw NotificationActionError.notSignedIn }
        try await actions.reply(
          text: text, roomId: action.roomId, threadId: action.threadId,
          eventId: action.eventId ?? "")
        clearNotifications(roomId: action.roomId)
      } catch NotificationActionError.notEncrypted {
        await replyRefused(action)
      } catch {
        await replyFailed(action)
      }
    case .markAsRead:
      await startSession?()
      do {
        try await actions?.markAsRead(roomId: action.roomId)
        clearNotifications(roomId: action.roomId)
      } catch {}
    }
  }
}

struct NotificationAction: Sendable, Equatable {
  enum Kind: Sendable, Equatable {
    case open
    case reply(String)
    case markAsRead
    case callBack
    case join(URL)
  }

  let kind: Kind
  let roomId: String
  let eventId: String?
  let threadId: String?
  let title: String
  let userId: String?
  let ring: CallRing?
  let isVoice: Bool?

  init?(
    actionIdentifier: String, userText: String?, userInfo: [AnyHashable: Any], title: String
  ) {
    guard let roomId = PushPayload.roomId(in: userInfo) else { return nil }
    switch actionIdentifier {
    case PushPayload.replyAction:
      guard let text = userText?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty
      else { return nil }
      kind = .reply(text)
    case PushPayload.markAsReadAction:
      kind = .markAsRead
    case MeetingReminderNotification.joinAction:
      guard let link = MeetingCard.webLink(userInfo[MeetingReminderNotification.linkKey])
      else { return nil }
      kind = .join(link)
    case MissedCall.callBackAction:
      kind = .callBack
    case UNNotificationDefaultActionIdentifier, MissedCall.messageAction:
      kind = .open
    default:
      return nil
    }
    self.roomId = roomId
    eventId = PushPayload.eventId(in: userInfo)
    threadId = PushPayload.threadId(in: userInfo)
    userId = PushPayload.userId(in: userInfo)
    ring = (userInfo[CallRingPayload.userInfoKey] as? [AnyHashable: Any]).flatMap(
      CallRing.init(payload:))
    isVoice = userInfo[MissedCall.isVoiceKey] as? Bool
    if userInfo[MeetingReminderNotification.stateKey] == nil {
      self.title = title
    } else if case .join = kind {
      self.title = userInfo[MeetingReminderNotification.titleKey] as? String ?? ""
    } else {
      self.title = ""
    }
  }

  static var categories: Set<UNNotificationCategory> {
    let reply = UNTextInputNotificationAction(
      identifier: PushPayload.replyAction, title: String(localized: "Reply"), options: [],
      textInputButtonTitle: String(localized: "Send"),
      textInputPlaceholder: String(localized: "Message"))
    let markAsRead = UNNotificationAction(
      identifier: PushPayload.markAsReadAction, title: String(localized: "Mark as read"),
      options: [])
    let others: Set<UNNotificationCategory> = [
      UNNotificationCategory(
        identifier: PushPayload.messageCategory, actions: [reply, markAsRead],
        intentIdentifiers: [], options: []),
      MissedCall.notificationCategory,
    ]
    return others.union(MeetingReminderNotification.categories)
  }

  static func replyFailureContent(for action: NotificationAction) -> UNMutableNotificationContent {
    let content = UNMutableNotificationContent()
    content.title = action.title
    content.body = String(localized: "Your reply was not sent. Open the chat to try again.")
    content.threadIdentifier = action.roomId
    content.userInfo = [PushPayload.roomIdKey: action.roomId]
    if let threadId = action.threadId { content.userInfo[PushPayload.threadIdKey] = threadId }
    return content
  }

  static func replyRefusalContent(for action: NotificationAction) -> UNMutableNotificationContent {
    let content = replyFailureContent(for: action)
    content.body = String(
      localized:
        "This chat is not encrypted yet, so nothing was sent. Turn on encryption in the chat info, or leave the chat."
    )
    return content
  }

  static func postReplyFailure(_ action: NotificationAction) async {
    await post(replyFailureContent(for: action))
  }

  static func postReplyRefusal(_ action: NotificationAction) async {
    await post(replyRefusalContent(for: action))
  }

  private static func post(_ content: UNMutableNotificationContent) async {
    let request = UNNotificationRequest(
      identifier: UUID().uuidString, content: content, trigger: nil)
    try? await UNUserNotificationCenter.current().add(request)
  }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate,
  PKPushRegistryDelegate
{
  @MainActor static var push: PushCenter?
  @MainActor static weak var accounts: AccountsCoordinator?
  private var voipRegistry: PKPushRegistry?
  @MainActor lazy var callSystem = AppComposition.callSystem

  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = self
    UNUserNotificationCenter.current().setNotificationCategories(NotificationAction.categories)
    let registry = PKPushRegistry(queue: .main)
    registry.delegate = self
    registry.desiredPushTypes = [.voIP]
    voipRegistry = registry
    return true
  }

  func application(
    _ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    Task { @MainActor in await Self.push?.didReceive(deviceToken: deviceToken) }
  }

  func application(
    _ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error
  ) {
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    ProblemReportService.checkRecording()
    let userInfo = notification.request.content.userInfo
    let roomId = PushPayload.roomId(in: userInfo)
    let ring = (userInfo[CallRingPayload.userInfoKey] as? [AnyHashable: Any]).flatMap(
      CallRing.init(payload:))
    let isReminder = MeetingReminderNotification.isReminder(
      category: notification.request.content.categoryIdentifier)
    let isSilent = notification.request.content.interruptionLevel == .passive
    let completion = MainThreadCompletion(completionHandler)
    Task { @MainActor in
      NotificationCenter.default.post(name: .encryptionKeysImported, object: nil)
      if let ring, await self.callSystem.reportIncoming(ring) == .ringing {
        completion.call([])
        return
      }
      let shows = isReminder || Self.push?.showsBanner(forRoom: roomId) ?? true
      completion.call(
        shows ? (isSilent ? [.list, .badge] : [.banner, .list, .sound, .badge]) : [])
    }
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    ProblemReportService.checkRecording()
    let content = response.notification.request.content
    let action = NotificationAction(
      actionIdentifier: response.actionIdentifier,
      userText: (response as? UNTextInputNotificationResponse)?.userText,
      userInfo: content.userInfo, title: content.title)
    let completion = MainThreadCompletion<Void> { _ in completionHandler() }
    Self.deliver(action, to: { await Self.route($0) }, then: { completion.call(()) })
  }

  nonisolated func pushRegistry(
    _ registry: PKPushRegistry, didUpdate pushCredentials: PKPushCredentials, for type: PKPushType
  ) {}

  nonisolated func pushRegistry(
    _ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload,
    for type: PKPushType, completion: @escaping () -> Void
  ) {
    ProblemReportService.checkRecording()
    let ring = CallRing(payload: payload.dictionaryPayload)
    let done = MainThreadCompletion<Void> { _ in completion() }
    Task { @MainActor in
      await self.receive(ring)
      done.call(())
    }
  }

  func receive(_ ring: CallRing?) async {
    guard let ring else {
      await callSystem.reportUnusable()
      return
    }
    let delivery = await callSystem.reportIncoming(ring)
    switch delivery {
    case .ringing:
      break
    case .answeredElsewhere, .remoteEnded:
      await callSystem.acknowledgePush(ring, as: delivery)
    case .failed:
      await callSystem.reportUnusable()
    }
  }

  nonisolated static func deliver(
    _ action: NotificationAction?,
    to handle: @escaping @MainActor @Sendable (NotificationAction) async -> Void,
    then complete: @escaping @MainActor @Sendable () -> Void
  ) {
    Task { @MainActor in
      if let action { await handle(action) }
      complete()
    }
  }

  @MainActor static func route(_ action: NotificationAction) async {
    if let accounts {
      await accounts.handle(action)
    } else {
      await push?.handle(action)
    }
  }
}

enum ApnsEnvironment {
  static var embeddedProfile: Data? {
    Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision").flatMap {
      try? Data(contentsOf: $0)
    }
  }

  static var isSimulator: Bool {
    #if targetEnvironment(simulator)
      true
    #else
      false
    #endif
  }

  static func isProduction(profile: Data? = embeddedProfile, isSimulator: Bool = isSimulator)
    -> Bool
  {
    if isSimulator { return false }
    guard let profile else { return true }
    let text = String(decoding: profile, as: UTF8.self)
    guard let key = text.range(of: "<key>aps-environment</key>"),
      let open = text.range(of: "<string>", range: key.upperBound..<text.endIndex),
      let close = text.range(of: "</string>", range: open.upperBound..<text.endIndex)
    else { return true }
    return text[open.upperBound..<close.lowerBound] != "development"
  }
}

struct SystemDeliveredNotifications: MissedCallNotifications {
  func add(_ request: UNNotificationRequest) async throws {
    try await UNUserNotificationCenter.current().add(request)
  }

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

final class MainThreadCompletion<Value>: @unchecked Sendable {
  private let body: (Value) -> Void

  init(_ body: @escaping (Value) -> Void) { self.body = body }

  @MainActor func call(_ value: Value) { body(value) }
}
