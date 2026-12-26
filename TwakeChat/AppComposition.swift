import AppShared
import Authentication
import Domain
import Foundation
import MatrixData
import People
import Room
import UIKit

struct AppComposition: Sendable {
  let registry: AccountRegistry
  let accessGroup: String
  let appLock: AppLock
  let badges: AccountBadges?
  let calls: AccountCallAvailability?
  var widgets: Widgets?
  var chatIndex: ChatIndex?

  @MainActor static let audioSession = AudioSessionCoordinator(session: SystemAudioSession())
  @MainActor static let network = NetworkPathWatcher()
  @MainActor static let callSystem = CallKitReporter(
    provider: CallKitProvider(), audio: audioSession)

  func sessionStore(_ slot: AccountSlot) -> KeychainSessionStore {
    KeychainSessionStore(
      service: "app.twake.ios.chat", accessGroup: accessGroup, account: slot.keychainAccount)
  }

  func callAvailability() -> ElementCallAvailability {
    ElementCallAvailability()
  }

  func callDecliner() -> AccountCallDecliner {
    AccountCallDecliner(locate: sessionLocation())
  }

  func missedCallCheck() -> AccountMissedCallCheck {
    AccountMissedCallCheck(locate: sessionLocation())
  }

  private func sessionLocation()
    -> @Sendable (String) -> AccountCallDecliner.SessionLocation?
  {
    let registry = registry
    let accessGroup = accessGroup
    return { slotId in
      let slot = AccountSlot(id: slotId)
      return AccountCallDecliner.SessionLocation(
        storeDirectory: registry.storeDirectory(for: slot),
        sessionStore: KeychainSessionStore(
          service: "app.twake.ios.chat", accessGroup: accessGroup, account: slot.keychainAccount))
    }
  }

  @MainActor
  func root(
    for slot: AccountSlot, onSessionChange: @escaping @Sendable (SessionChange) -> Void
  ) -> RootCoordinator {
    let driveSecrets = KeychainSecretStore(service: "app.twake.ios.chat.drive", accessGroup: nil)
    let contactMatches = ContactMatchCache(
      container: AppGroupContainer().containerURL() ?? FileManager.default.temporaryDirectory)
    if SystemAddressBook.isAccessRevoked { contactMatches.removeAll() }
    let signOuts = AsyncStream<Void>.makeStream()
    let repository = MatrixAuthenticationRepository(
      storeDirectory: registry.storeDirectory(for: slot), sessionStore: sessionStore(slot),
      signsOutWithoutStore: true,
      onSessionChange: { [widgets] change in
        widgets?.sessionChanged(change, in: slot)
        if case .signedOut(let userId) = change {
          TwakeDriveProxy.forget(userId: userId, in: driveSecrets)
          signOuts.continuation.yield()
        }
        contactMatches.sessionChanged(change)
        onSessionChange(change)
      },
      outgoingDirectory: OutgoingFiles.directory(for: slot.id),
      background: SystemBackgroundAssertions(),
      listedUserId: { [registry] in registry.load()?.account(slot: slot)?.userId })
    func url(_ key: String) -> URL? {
      (Bundle.main.object(forInfoDictionaryKey: key) as? String).flatMap {
        $0.isEmpty ? nil : URL(string: $0)
      }
    }
    let configuration = SignInConfiguration(
      registrationURL: url("RegistrationURL"), workplaceHomeserver: url("WorkplaceHomeserver"),
      defaultHomeserver: E2EHarness.homeserver ?? url("DefaultHomeserver"),
      privacyURL: url("PrivacyURL") ?? URL(string: "https://twake.app/policy")!)
    let messageIndex = MessageIndex(authentication: repository)
    let roomList = RoomListProxy(authentication: repository, index: messageIndex)
    let capabilities = ServerCapabilitiesProxy(
      authentication: repository, build: BuildServices.from(.main))
    let devices = DevicesProxy(authentication: repository)
    let recoveryVault = TomRecoveryVault(authentication: repository, capabilities: capabilities)
    let accountSettings = AccountSettingsProxy(
      authentication: repository, recoveryVault: recoveryVault, capabilities: capabilities,
      contactMatches: contactMatches)
    let linkPreviews = LinkPreviewProxy(authentication: repository)
    let spaces = SpacesProxy(authentication: repository)
    let reports = ReportProxy(authentication: repository)
    let mediaPreviews = MediaPreviewProxy(authentication: repository)
    Task { [weak linkPreviews, weak spaces, weak reports, weak mediaPreviews] in
      for await _ in signOuts.stream {
        await reports?.forget()
        await linkPreviews?.forget()
        await spaces?.forget()
        await mediaPreviews?.forget()
      }
    }
    let syncBroadcast = repository.syncStates
    let root = RootCoordinator(
      repository: repository, roomList: roomList, archive: roomList,
      publicRooms: PublicRoomsProxy(authentication: repository),
      spaces: spaces,
      folders: FoldersProxy(authentication: repository),
      notificationSchedule: NotificationScheduleProxy(authentication: repository),
      linkPreviews: linkPreviews,
      makeTimeline: {
        TimelineProxy(
          roomId: $0, authentication: repository, only: $1, index: messageIndex,
          capabilities: capabilities)
      },
      makeThreadTimeline: {
        TimelineProxy(
          roomId: $0, authentication: repository, threadRoot: $1, index: messageIndex,
          capabilities: capabilities)
      },
      media: MediaProxy(authentication: repository),
      roomDetails: RoomDetailsProxy(
        authentication: repository,
        capabilities: capabilities,
        index: messageIndex,
        reports: reports,
        isActive: {
          let active = {
            MainActor.assumeIsolated { UIApplication.shared.applicationState == .active }
          }
          if Thread.isMainThread { return active() }
          return DispatchQueue.main.sync(execute: active)
        },
        isPresencePaused: { await !Self.network.dataSaver.policy.pollsPresence }),
      roomSearch: RoomSearchProxy(authentication: repository, index: messageIndex),
      savedMessages: SavedMessagesProxy(authentication: repository),
      threadPrefs: ThreadPrefsProxy(authentication: repository, capabilities: capabilities),
      activityReactions: ActivityReactionsProxy(authentication: repository),
      roomLinks: RoomLinkProxy(authentication: repository),
      accountSettings: accountSettings,
      deviceUnlock: DeviceUnlocker(encryption: accountSettings, vault: recoveryVault),
      people: PeopleProxy(authentication: repository, capabilities: capabilities),
      push: url("PushGatewayURL").map {
        PusherProxy(
          authentication: repository, gatewayURL: $0.absoluteString,
          deviceName: "Twake Chat on \(UIDevice.current.model)")
      },
      notificationActions: NotificationActionProxy(authentication: repository),
      verification: VerificationProxy(authentication: repository),
      devices: devices, chatDisplay: ChatDisplayDefaults(),
      appLock: appLock, sync: repository, sessionExpiry: repository,
      syncStates: { syncBroadcast.states() },
      meetCalls: MeetCallProxy(authentication: repository, capabilities: capabilities),
      roomCalls: RecordedRoomCalls(
        base: ElementCallProxy(
          authentication: repository, fallbackURL: url("ElementCallURL"),
          clientId: Bundle.main.bundleIdentifier ?? "app.twake.ios.chat",
          background: SystemBackgroundAssertions()),
        record: { [calls] in calls?.recordKnown($0, for: slot) },
        allows: { await repository.allowsSending(roomId: $0) }),
      identity: IdentityServerProxy(
        authentication: repository, capabilities: capabilities, contactMatches: contactMatches),
      addressBook: SystemAddressBook(),
      twakeContacts: TomContactsProxy(authentication: repository, capabilities: capabilities),
      gifs: url("TwakeProxyURL").map { GifProxy(baseURL: $0, authentication: repository) },
      drive: TwakeDriveProxy(
        authentication: repository, capabilities: capabilities, secrets: driveSecrets),
      signInConfiguration: configuration, webAuthenticator: SystemWebAuthenticator(),
      capabilities: capabilities, accountDeletion: devices,
      analytics: AnalyticsProxy(authentication: repository),
      knockRequests: KnockRequestsProxy(authentication: repository),
      mediaPreviews: mediaPreviews, dataSaver: Self.network.dataSaver,
      activitySharing: ActivitySharingProxy(authentication: repository), client: repository,
      messageIndex: messageIndex)
    root.meetingReminderRepository = MeetingReminderProxy(authentication: repository)
    if let widgets {
      root.widgetSettings = widgets
      root.onRooms = { widgets.roomsChanged($0, favourites: $1, slot: slot, media: $2) }
    }
    if let chatIndex {
      root.onIndexedRooms = { rooms, favourites, isComplete, media in
        chatIndex.roomsChanged(
          rooms, favourites: favourites, isComplete: isComplete, slot: slot, media: media,
          isGone: { await roomList.stay(roomId: $0) == .gone })
      }
      root.onRoomGone = { chatIndex.roomGone($0, slot: slot) }
    }
    root.scrollMemory = .stored(in: ScrollPlaceStore.inAppGroup(), for: slot)
    root.lifecycle.badgeTotal = { [registry, badges] count in
      guard let badges else { return count }
      badges.record(count, for: slot)
      return badges.total(for: registry.load() ?? AccountList(), including: slot)
    }
    return root
  }
}

extension MatrixAuthenticationRepository: Closable {}

extension MessageIndex: Closable {}

struct RecordedRoomCalls: RoomCallRepository {
  let base: any RoomCallRepository
  let record: @Sendable (Bool?) -> Void
  var allows: @Sendable (String) async -> Bool = { _ in true }

  func availability() async -> CallAvailability {
    let value = await base.availability()
    record(value.knownAvailable)
    return value
  }

  func passiveAvailability() async -> CallAvailability {
    let value = await base.passiveAvailability()
    record(value.knownAvailable)
    return value
  }

  func isAvailable() async -> Bool {
    await availability() == .available
  }

  func runningCallIsVoice(roomId: String) async -> Bool? {
    await base.runningCallIsVoice(roomId: roomId)
  }

  func runningCallWindow(roomId: String) async -> RunningCallWindow? {
    await base.runningCallWindow(roomId: roomId)
  }

  func participants(roomId: String, userIds: [String]) async -> [CallParticipant] {
    await base.participants(roomId: roomId, userIds: userIds)
  }

  func decline(roomId: String, notificationEventId: String) async {
    await base.decline(roomId: roomId, notificationEventId: notificationEventId)
  }

  func callStates(roomId: String) async -> AsyncStream<RoomCallState> {
    await base.callStates(roomId: roomId)
  }

  func incomingRingSignals(roomId: String, ringEventId: String) async -> IncomingRingWatch {
    await base.incomingRingSignals(roomId: roomId, ringEventId: ringEventId)
  }

  func open(roomId: String, intent: CallIntent, presentation: CallPresentation)
    async throws(RoomCallError) -> any CallWidgetSession
  {
    guard await allows(roomId) else { throw .notEncrypted }
    return try await base.open(roomId: roomId, intent: intent, presentation: presentation)
  }
}
