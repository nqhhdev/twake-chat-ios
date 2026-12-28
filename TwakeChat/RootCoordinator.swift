import Authentication
import ChatList
import DesignSystem
import Domain
import Foundation
import Observation
import People
import Room
import Settings
import SwiftUI

protocol Closable: Sendable {
  func close() async
}

@MainActor @Observable
final class RootCoordinator {
  enum State: Equatable {
    case restoring
    case restored(UserSession?)
    case restoreFailed
  }

  private(set) var state: State = .restoring
  private(set) var logOutErrorMessage: String?
  var asksToLogOutWithoutKeys = false
  @ObservationIgnored var onServerNotInformed: @MainActor () -> Void = {}

  private(set) var authentication: AuthenticationCoordinator?

  @ObservationIgnored private let repository: any AuthenticationRepository
  @ObservationIgnored private let sessionExpiry: (any SessionExpiry)?
  @ObservationIgnored private(set) var expiryWatch: Task<Void, Never>?
  @ObservationIgnored private let client: (any Closable)?
  @ObservationIgnored let messageIndex: (any Closable)?
  var sessionExpiredNotice = false
  @ObservationIgnored private let roomList: (any RoomListRepository)?
  @ObservationIgnored private let archive: (any ArchivedRoomsRepository)?
  @ObservationIgnored private let publicRooms: (any PublicRoomsRepository)?
  @ObservationIgnored private let spaces: (any SpacesRepository)?
  @ObservationIgnored private let folders: (any FoldersRepository)?
  @ObservationIgnored private let notificationSchedule: (any NotificationScheduleRepository)?
  @ObservationIgnored private let linkPreviews: (any LinkPreviewRepository)?
  @ObservationIgnored private let makeTimeline: (String, RoomContentKind?) -> any TimelineRepository
  @ObservationIgnored private let makeThreadTimeline: (String, String) -> any TimelineRepository
  @ObservationIgnored private let media: any MediaRepository
  @ObservationIgnored private let roomDetails: (any RoomDetailsRepository)?
  @ObservationIgnored private let roomSearch: (any RoomSearchRepository)?
  @ObservationIgnored private let savedMessages: (any SavedMessagesRepository)?
  @ObservationIgnored private let threadPrefs: (any ThreadPrefsRepository)?
  @ObservationIgnored private let activityReactions: (any ActivityReactionsRepository)?
  @ObservationIgnored private let accountSettings: (any AccountSettingsRepository)?
  @ObservationIgnored private let people: (any PeopleRepository)?
  @ObservationIgnored private let identity: (any IdentityRepository)?
  @ObservationIgnored let capabilities: (any ServerCapabilitiesRepository)?
  @ObservationIgnored private let accountDeletion: (any AccountDeletionRepository)?
  @ObservationIgnored private let analyticsRepository: (any AnalyticsRepository)?
  @ObservationIgnored private let addressBook: (any AddressBook)?
  @ObservationIgnored private let twakeContactsRepository: (any TwakeContactsRepository)?
  @ObservationIgnored let meetCalls: (any MeetCallRepository)?
  @ObservationIgnored let roomCalls: (any RoomCallRepository)?
  @ObservationIgnored private let gifs: (any GifRepository)?
  @ObservationIgnored private let drive: (any TwakeDriveRepository)?
  @ObservationIgnored let push: PushCenter
  @ObservationIgnored let lifecycle: AppLifecycle
  @ObservationIgnored let syncStates: @Sendable () -> AsyncStream<SyncState>
  @ObservationIgnored private(set) var links: LinkRouter!
  @ObservationIgnored let shares: ShareCenter
  @ObservationIgnored let shareSuggestions = ShareSuggestions()
  @ObservationIgnored private let verificationRepository: (any VerificationRepository)?
  @ObservationIgnored private let deviceUnlock: DeviceUnlocker?
  @ObservationIgnored private weak var unlockedSignIn: SignedInViewModel?
  var unsavedRecoveryKey: String?
  @ObservationIgnored private let devicesRepository: (any DevicesRepository)?
  @ObservationIgnored private let chatDisplay: (any ChatDisplaySettingsStore)?
  @ObservationIgnored let appLock: AppLock?
  @ObservationIgnored private let signInConfiguration: SignInConfiguration
  @ObservationIgnored private let webAuthenticator: any WebAuthenticator
  @ObservationIgnored private let knockRequests: (any KnockRequestsRepository)?
  @ObservationIgnored private let mediaPreviews: (any MediaPreviewRepository)?
  @ObservationIgnored private let dataSaver: DataSaver?
  @ObservationIgnored private let activitySharing: (any ActivitySharingRepository)?

  init(
    repository: any AuthenticationRepository, roomList: (any RoomListRepository)? = nil,
    archive: (any ArchivedRoomsRepository)? = nil,
    publicRooms: (any PublicRoomsRepository)? = nil,
    spaces: (any SpacesRepository)? = nil,
    folders: (any FoldersRepository)? = nil,
    notificationSchedule: (any NotificationScheduleRepository)? = nil,
    linkPreviews: (any LinkPreviewRepository)? = nil,
    makeTimeline: @escaping (String, RoomContentKind?) -> any TimelineRepository = { _, _ in
      UnavailableTimeline()
    },
    makeThreadTimeline: @escaping (String, String) -> any TimelineRepository = { _, _ in
      UnavailableTimeline()
    },
    media: any MediaRepository = UnavailableMedia(),
    roomDetails: (any RoomDetailsRepository)? = nil,
    roomSearch: (any RoomSearchRepository)? = nil,
    savedMessages: (any SavedMessagesRepository)? = nil,
    threadPrefs: (any ThreadPrefsRepository)? = nil,
    activityReactions: (any ActivityReactionsRepository)? = nil,
    roomLinks: (any RoomLinkRepository)? = nil,
    accountSettings: (any AccountSettingsRepository)? = nil,
    deviceUnlock: DeviceUnlocker? = nil,
    people: (any PeopleRepository)? = nil, push: (any PushRepository)? = nil,
    notificationActions: (any NotificationActionRepository)? = nil,
    verification: (any VerificationRepository)? = nil, devices: (any DevicesRepository)? = nil,
    chatDisplay: (any ChatDisplaySettingsStore)? = nil, appLock: AppLock? = nil,
    lifecycleClock: any Clock<Duration> = ContinuousClock(),
    sync: (any SyncLifecycle)? = nil, sessionExpiry: (any SessionExpiry)? = nil,
    syncStates: @escaping @Sendable () -> AsyncStream<SyncState> = { AsyncStream { $0.finish() } },
    meetCalls: (any MeetCallRepository)? = nil, roomCalls: (any RoomCallRepository)? = nil,
    identity: (any IdentityRepository)? = nil, addressBook: (any AddressBook)? = nil,
    twakeContacts: (any TwakeContactsRepository)? = nil,
    gifs: (any GifRepository)? = nil,
    drive: (any TwakeDriveRepository)? = nil,
    signInConfiguration: SignInConfiguration, webAuthenticator: any WebAuthenticator,
    capabilities: (any ServerCapabilitiesRepository)? = nil,
    accountDeletion: (any AccountDeletionRepository)? = nil,
    analytics: (any AnalyticsRepository)? = nil,
    knockRequests: (any KnockRequestsRepository)? = nil,
    mediaPreviews: (any MediaPreviewRepository)? = nil, dataSaver: DataSaver? = nil,
    activitySharing: (any ActivitySharingRepository)? = nil,
    shares: ShareCenter = ShareCenter(), client: (any Closable)? = nil,
    messageIndex: (any Closable)? = nil
  ) {
    self.client = client
    self.messageIndex = messageIndex
    self.shares = shares
    self.analyticsRepository = analytics
    self.capabilities = capabilities
    self.accountDeletion = accountDeletion
    self.identity = identity
    self.addressBook = addressBook
    self.twakeContactsRepository = twakeContacts
    self.gifs = gifs
    self.drive = drive
    let pushCenter = PushCenter(repository: push, actions: notificationActions)
    self.sessionExpiry = sessionExpiry
    self.push = pushCenter
    self.lifecycle = AppLifecycle(sync: sync, push: pushCenter, clock: lifecycleClock)
    self.syncStates = syncStates
    self.verificationRepository = verification
    self.devicesRepository = devices
    self.chatDisplay = chatDisplay
    self.appLock = appLock
    self.repository = repository
    self.roomList = roomList
    self.archive = archive
    self.publicRooms = publicRooms
    self.spaces = spaces
    self.folders = folders
    self.notificationSchedule = notificationSchedule
    self.linkPreviews = linkPreviews
    self.makeTimeline = makeTimeline
    self.makeThreadTimeline = makeThreadTimeline
    self.media = media
    self.roomDetails = roomDetails
    self.roomSearch = roomSearch
    self.savedMessages = savedMessages
    self.threadPrefs = threadPrefs
    self.activityReactions = activityReactions
    self.accountSettings = accountSettings
    self.meetCalls = meetCalls
    self.roomCalls = roomCalls
    self.deviceUnlock = deviceUnlock
    self.people = people
    self.signInConfiguration = signInConfiguration
    self.webAuthenticator = webAuthenticator
    self.knockRequests = knockRequests
    self.mediaPreviews = mediaPreviews
    self.dataSaver = dataSaver
    self.activitySharing = activitySharing
    self.links = LinkRouter(rooms: roomLinks, openDirectChat: openDirectChat())
    pushCenter.startSession = { [weak self] in await self?.start() }
  }

  @ObservationIgnored private var chatList:
    (signedIn: SignedInViewModel, viewModel: ChatListViewModel)?

  func chatList(for signedIn: SignedInViewModel) -> ChatListViewModel? {
    if let chatList, chatList.signedIn === signedIn { return chatList.viewModel }
    guard let roomList else { return nil }
    let viewModel = ChatListViewModel(
      repository: roomList, media: media, archive: archive, publicRooms: publicRooms,
      spaces: spaces, messageSearch: roomSearch, doNotDisturb: doNotDisturb(),
      saved: savedMessages, threadPrefs: threadPrefs, activityReactions: activityReactions,
      people: people,
      reports: roomDetails?.reports,
      block: blockPerson(),
      openPerson: openDirectChat(),
      previewTimeline: { [makeTimeline] roomId in makeTimeline(roomId, nil) },
      presence: presenceLookup(),
      folders: folders,
      calls: roomCalls,
      onRoomGone: { [weak self, shareSuggestions] in
        shareSuggestions.forget($0)
        self?.onRoomGone?($0)
      },
      logOut: { [weak signedIn, push, shareSuggestions] in
        guard let signedIn else { return false }
        await push.stop()
        shareSuggestions.forgetAll()
        await signedIn.logOut()
        return signedIn.errorMessage == nil
      })
    viewModel.mediaPreviews = mediaPreviews
    viewModel.dataSaver = dataSaver
    viewModel.onRooms = { [weak self, weak viewModel] rooms, favourites in
      guard let self, let viewModel else { return }
      onRooms?(rooms, favourites, media)
      onIndexedRooms?(rooms, favourites, !viewModel.followsOlderRooms, media)
    }
    chatList = (signedIn, viewModel)
    lifecycle.unreadCount = { [weak viewModel] in viewModel?.knownUnread }
    return viewModel
  }

  @ObservationIgnored private var personCalls: (signedIn: SignedInViewModel, caller: PersonCaller)?

  func personCaller(for signedIn: SignedInViewModel) -> PersonCaller? {
    if let personCalls, personCalls.signedIn === signedIn { return personCalls.caller }
    guard let people, let roomCalls else { return nil }
    let caller = PersonCaller(
      ownUserId: signedIn.userId, people: people,
      callsAvailable: { await roomCalls.isAvailable() },
      mayStart: { [appLock] in appLock?.isLocked != true },
      start: { [push] call in push.pendingCall = call })
    personCalls = (signedIn, caller)
    return caller
  }

  func stopPersonCalls() {
    personCalls?.caller.stop()
    personCalls = nil
    push.pendingCall = nil
  }

  func forgetActivity() {
    lifecycle.unreadCount = { nil }
    stopPersonCalls()
    chatList?.viewModel.forgetActivity()
  }

  private func presenceLookup() -> (@Sendable (String) async -> Presence?)? {
    guard let roomDetails else { return nil }
    return { userId in await roomDetails.presence(of: userId) }
  }

  func room(for summary: RoomSummary, onLeft: @escaping @MainActor () -> Void) -> RoomViewModel {
    let room = RoomViewModel(
      roomId: summary.id, roomName: summary.name, roomAvatar: summary.avatar,
      repository: makeTimeline(summary.id, nil), media: media,
      details: roomDetails,
      onLeft: { [shareSuggestions, push] in
        push.roomLeft?(summary.id)
        shareSuggestions.forget(summary.id)
        onLeft()
      },
      forwardTargets: { [weak self] in self?.chatList?.viewModel.loadedRooms ?? [] },
      invitePeople: invitePeople(),
      contentTimeline: { [makeTimeline] kind in makeTimeline(summary.id, kind) },
      openDirectChat: openDirectChat(), search: roomSearch,
      isArchived: summary.isArchived, rejoin: rejoin(summary.id), linkPreviews: linkPreviews,
      checkSession: sessionCheck(), display: displaySettings(), blocking: blocking(),
      saved: savedMessages,
      threadTimeline: { [makeThreadTimeline] root in makeThreadTimeline(summary.id, root) },
      threadPrefs: threadPrefs, scrollMemory: scrollMemory, gifs: gifs,
      drive: driveAccess(), knockRequests: knockRequests, mediaPreviews: mediaPreviews,
      dataSaver: dataSaver)
    shareSuggestions.follow(room)
    return room
  }

  @ObservationIgnored var scrollMemory = TimelineScrollMemory()
  @ObservationIgnored var onRooms:
    (@MainActor ([RoomSummary], [RoomSummary], any MediaRepository) -> Void)?
  @ObservationIgnored var onIndexedRooms:
    (@MainActor ([RoomSummary], [RoomSummary], Bool, any MediaRepository) -> Void)?
  @ObservationIgnored var onRoomGone: (@MainActor (String) -> Void)?
  @ObservationIgnored var widgetSettings: (any WidgetSettings)?
  @ObservationIgnored var meetingReminders: MeetingReminders?
  @ObservationIgnored var meetingReminderRepository: (any MeetingReminderRepository)?
  @ObservationIgnored private var startWaiters: [CheckedContinuation<Void, Never>] = []

  func followMeetingReminders(userId: String) async {
    guard let meetingReminders, let meetingReminderRepository else { return }
    push.roomLeft = { [weak meetingReminders] roomId in
      Task { await meetingReminders?.forget(roomId: roomId, userId: userId) }
    }
    var source = MeetingReminderSource(userId: userId, repository: meetingReminderRepository)
    if let accountSettings {
      source.isDoNotDisturbOn = { await accountSettings.doNotDisturbAnswer() }
    }
    if let capabilities, let notificationSchedule {
      source.schedule = MeetingReminderSource.quietHours(
        userId: userId, capabilities: capabilities, repository: notificationSchedule)
    }
    await meetingReminders.follow(source)
  }

  func joinMeeting(
    roomId: String, link: URL, title: String, in callCenter: CallCenter,
    openOutside: @escaping @MainActor (URL) -> Void
  ) async {
    await start()
    if state == .restoring {
      await withCheckedContinuation { startWaiters.append($0) }
    }
    guard let meetCalls else { return openOutside(link) }
    let calls = MeetCallViewModel(
      roomId: roomId, repository: meetCalls, system: callCenter.callSystem, center: callCenter,
      title: { title })
    await calls.load()
    await calls.join(link, openOutside: openOutside)
  }

  private func resumeStartWaiters() {
    let waiters = startWaiters
    startWaiters = []
    for waiter in waiters { waiter.resume() }
  }

  private func doNotDisturb() -> ChatListViewModel.DoNotDisturb? {
    guard let accountSettings else { return nil }
    return ChatListViewModel.DoNotDisturb(
      isOn: { await accountSettings.isDoNotDisturbOn() },
      turnOff: {
        do {
          try await accountSettings.setDoNotDisturb(false)
          return true
        } catch {
          return false
        }
      })
  }

  private func driveAccess() -> DriveAccess? {
    guard let drive else { return nil }
    return DriveAccess(repository: drive) { [webAuthenticator] request throws(DriveError) in
      do throws(WebAuthenticationError) {
        return try await webAuthenticator.authenticate(
          url: request.url, callbackScheme: request.callbackScheme)
      } catch {
        throw error == .cancelled ? .cancelled : .signInFailed
      }
    }
  }

  private func blockPerson() -> (@Sendable (String) async -> Bool)? {
    guard let accountSettings else { return nil }
    return { userId in
      do {
        try await accountSettings.block(userId: userId)
        return true
      } catch {
        return false
      }
    }
  }

  private func blocking() -> RoomViewModel.Blocking? {
    guard let accountSettings else { return nil }
    return RoomViewModel.Blocking(
      isBlocked: { userId in
        ((try? await accountSettings.blockedUsers()) ?? []).contains { $0.id == userId }
      },
      unblock: { userId in
        do {
          try await accountSettings.unblock(userId: userId)
          return true
        } catch {
          return false
        }
      })
  }

  private func displaySettings() -> @MainActor () -> ChatDisplaySettings {
    { [weak self] in
      self?.settings?.viewModel.chatDisplay ?? self?.chatDisplay?.load() ?? ChatDisplaySettings()
    }
  }

  private func sessionCheck() -> (@Sendable () async -> SessionWarning?)? {
    guard let verificationRepository, let accountSettings else { return nil }
    return {
      SessionWarning.of(
        verification: await verificationRepository.state(),
        recovery: await accountSettings.recoveryStatus())
    }
  }

  @ObservationIgnored private var isUnlockingDevice = false

  func sessionCheckAfterUnlock() -> (@Sendable () async -> SessionWarning?)? {
    guard !E2EHarness.skipsSessionPrompt, let check = sessionCheck() else { return nil }
    return { [weak self] in
      while await self?.isUnlockingDevice == true {
        try? await Task.sleep(for: .milliseconds(250))
        if Task.isCancelled { return nil }
      }
      return await check()
    }
  }

  func unlockDevice(for signedIn: SignedInViewModel) async {
    guard let deviceUnlock, unlockedSignIn !== signedIn else { return }
    unlockedSignIn = signedIn
    isUnlockingDevice = true
    defer { isUnlockingDevice = false }
    switch await deviceUnlock.run() {
    case .setUpNotSaved(let key): unsavedRecoveryKey = key
    case .verifiedFromVault, .recoveredUnverified:
      NotificationCenter.default.post(name: .encryptionKeysImported, object: nil)
    case .alreadyVerified, .setUp, .needsKey: break
    }
  }

  private func rejoin(_ roomId: String) -> (@MainActor () async -> Bool)? {
    guard let archive else { return nil }
    return {
      do {
        try await archive.rejoin(roomId: roomId)
        return true
      } catch {
        return false
      }
    }
  }

  private func openDirectChat() -> (@MainActor (String) async -> Bool)? {
    guard let people else { return nil }
    return { [push] userId in
      if let roomId = await people.existingDirectChat(with: userId) {
        push.pendingRoomId = roomId
      } else {
        push.pendingDraftUserId = userId
      }
      return true
    }
  }

  private func invitePeople() -> InvitePeople? {
    guard let people, let roomDetails else { return nil }
    return InvitePeople { [identity] roomId, onInvited in
      let search = PeopleSearchViewModel(
        mode: .invite, repository: people, onOpen: { _, _ in },
        invite: { userIds in
          do {
            let failed = try await roomDetails.invite(userIds: userIds, roomId: roomId)
            if failed.count < userIds.count { onInvited() }
            return failed
          } catch {
            return userIds
          }
        },
        identity: identity,
        inviteAddresses: { addresses in
          guard let identity else { return addresses }
          var failed: [ContactAddress] = []
          for address in addresses {
            do {
              try await identity.invite(address, roomId: roomId)
            } catch {
              failed.append(address)
            }
          }
          if failed.count < addresses.count { onInvited() }
          return failed
        })
      return AnyView(InviteScreen(viewModel: search))
    }
  }

  @ObservationIgnored private var settings:
    (signedIn: SignedInViewModel, viewModel: SettingsViewModel)?

  func settings(for signedIn: SignedInViewModel) -> SettingsViewModel {
    if let settings, settings.signedIn === signedIn { return settings.viewModel }
    let viewModel = SettingsViewModel(
      userId: signedIn.userId, repository: accountSettings ?? UnavailableAccountSettings(),
      media: media, verification: verificationRepository.map(VerificationViewModel.init),
      devices: devicesRepository.map(DevicesViewModel.init), chatDisplay: chatDisplay,
      appLock: appLock, dataSaver: dataSaver,
      logOut: logOutAction(of: signedIn, savingKeys: true))
    viewModel.saveMessageKeys = { [repository, push] in
      guard await repository.saveMessageKeys() else { return false }
      await push.stop()
      guard await repository.saveMessageKeys() else {
        await push.registerAgain()
        return false
      }
      return true
    }
    viewModel.logOutWithoutSavingKeys = logOutAction(of: signedIn, savingKeys: false)
    viewModel.mediaPreviews = mediaPreviews
    viewModel.widgets = widgetSettings
    viewModel.activitySharing = activitySharing
    viewModel.meetingReminders = meetingReminders
    viewModel.isInCall = { [weak lifecycle] in lifecycle?.isSyncNeeded() ?? false }
    viewModel.personalQR.openLink = { [weak self] url in _ = self?.links.handle(url) }
    if let capabilities, let notificationSchedule {
      viewModel.notificationSchedule = NotificationScheduleViewModel(
        userId: signedIn.userId, capabilities: capabilities, repository: notificationSchedule)
    }
    if let capabilities {
      viewModel.appGrid = AppGridViewModel(capabilities: capabilities)
      viewModel.help = HelpViewModel(
        capabilities: capabilities, openDirectChat: openDirectChat(),
        reporter: ProblemReportService.inAppGroup())
    }
    if let capabilities, let analyticsRepository {
      viewModel.usageAnalytics = UsageAnalyticsViewModel(
        analytics: Analytics(
          capabilities: capabilities, repository: analyticsRepository,
          appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
            as? String ?? "0"))
    }
    if let capabilities, let accountDeletion {
      viewModel.deleteAccount = DeleteAccountViewModel(
        userId: signedIn.userId, capabilities: capabilities, repository: accountDeletion,
        signOut: { [weak self] in await self?.accountDeleted() })
    }
    settings = (signedIn, viewModel)
    return viewModel
  }

  func peopleSearch(
    mode: PeopleSearchViewModel.Mode, onOpen: @escaping @MainActor (String, String) -> Void
  ) -> PeopleSearchViewModel {
    PeopleSearchViewModel(
      mode: mode, repository: people ?? UnavailablePeople(), onOpen: onOpen, identity: identity)
  }

  func twakeContacts() -> TwakeContactsViewModel? {
    twakeContactsRepository.map(TwakeContactsViewModel.init)
  }

  func phoneContacts() -> PhoneContactsViewModel? {
    guard let identity, let addressBook else { return nil }
    return PhoneContactsViewModel(addressBook: addressBook, identity: identity)
  }

  @ObservationIgnored private var started = false

  private func makeAuthentication(session: UserSession?) -> AuthenticationCoordinator {
    AuthenticationCoordinator(
      repository: repository, configuration: signInConfiguration,
      webAuthenticator: webAuthenticator,
      session: session, onServerNotInformed: onServerNotInformed)
  }

  func start() async {
    guard !started else { return }
    started = true
    state = .restoring
    defer { resumeStartWaiters() }
    logOutErrorMessage = nil
    let session: UserSession?
    do {
      session = try await repository.restoreSession()
    } catch {
      if Self.keepsCachedSession(error), let cached = await repository.peekStoredSession() {
        session = cached
      } else {
        state = .restoreFailed
        started = false
        return
      }
    }
    state = .restored(session)
    authentication = makeAuthentication(session: session)
    watchSessionExpiry()
  }

  private static func keepsCachedSession(_ error: AuthenticationError) -> Bool {
    switch error {
    case .network, .serverUnreachable: true
    case .invalidCredentials, .invalidHomeserverURL, .serverNotInformed, .unknown:
      false
    }
  }

  private func watchSessionExpiry() {
    guard expiryWatch == nil, let sessionExpiry else { return }
    expiryWatch = Task { [weak self] in
      for await _ in await sessionExpiry.sessionExpirations() {
        await self?.sessionExpired()
      }
    }
  }

  func applyCommonSettingsLanguage() async {
    guard let accountSettings else { return }
    let language = await accountSettings.commonSettingsLanguage()
    if language == nil, await capabilities?.current().tom != nil { return }
    CommonSettingsLanguage().apply(language)
  }

  private func logOutAction(
    of signedIn: SignedInViewModel, savingKeys: Bool
  ) -> @MainActor () async -> Bool {
    { [weak signedIn, push, shareSuggestions] in
      guard let signedIn else { return false }
      await push.stop()
      shareSuggestions.forgetAll()
      await signedIn.logOut(savingKeys: savingKeys)
      return signedIn.errorMessage == nil
    }
  }

  func accountDeleted() async {
    guard case .restored = state, case .signedIn? = authentication?.screen else { return }
    await push.stop()
    shareSuggestions.forgetAll()
    try? await repository.logout()
    chatList = nil
    state = .restored(nil)
    authentication = makeAuthentication(session: nil)
  }

  func sessionExpired() async {
    guard case .restored = state, case .signedIn? = authentication?.screen else { return }
    await push.stop()
    shareSuggestions.forgetAll()
    try? await repository.logout()
    guard (try? await repository.restoreSession()) == nil else { return }
    chatList = nil
    sessionExpiredNotice = true
    state = .restored(nil)
    authentication = makeAuthentication(session: nil)
  }

  func retire() async {
    expiryWatch?.cancel()
    await lifecycle.stop()
    await client?.close()
    await messageIndex?.close()
  }

  func discardSession() async {
    try? await repository.logout()
  }

  func logOutAfterFailedRestore(savingKeys: Bool = true) async {
    guard state == .restoreFailed, !started else { return }
    started = true
    logOutErrorMessage = nil
    if savingKeys, await !repository.saveMessageKeys() {
      asksToLogOutWithoutKeys = true
      started = false
      return
    }
    do {
      if savingKeys {
        try await repository.logout()
      } else {
        try await repository.logoutWithoutSavingKeys()
      }
    } catch AuthenticationError.serverNotInformed {
      onServerNotInformed()
    } catch {
      logOutErrorMessage = String(localized: "Could not log out. Please try again.")
      started = false
      return
    }
    shareSuggestions.forgetAll()
    state = .restored(nil)
    authentication = makeAuthentication(session: nil)
  }
}
