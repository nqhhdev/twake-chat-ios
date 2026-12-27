import DesignSystem
import Domain
import Foundation
import Observation
import SwiftUI

/// The Settings tab, as the Flutter `settings` page lists it (`SettingEnum`): the profile, Privacy & Security (chat
/// backup with the recovery key), Notifications (the defaults for direct and group chats), About, and Logout. Logging out
/// is the app's job, passed in like the chat list's (ADR 0005).
@MainActor @Observable
public final class SettingsViewModel {
  public let userId: String
  public private(set) var displayName: String
  /// The user's picture, or `nil`.
  public private(set) var avatar: MediaReference?
  @ObservationIgnored private let media: (any MediaRepository)?
  /// Emoji verification of this session; `nil` hides it.
  @ObservationIgnored public let verification: VerificationViewModel?
  /// The account's sessions; `nil` hides them.
  @ObservationIgnored public let devices: DevicesViewModel?
  @ObservationIgnored public let personalQR: PersonalQRViewModel
  public private(set) var recoveryStatus: RecoveryStatus = .unknown
  public private(set) var directMode: NotificationMode = .allMessages
  public private(set) var groupMode: NotificationMode = .allMessages
  public private(set) var isWorking = false
  public private(set) var errorMessage: String?
  /// The recovery key just created, shown once so the user can save it.
  public private(set) var newRecoveryKey: String?
  public private(set) var didRecover = false
  public private(set) var isLoggingOut = false
  public var asksToLogOutWithoutKeys = false
  @ObservationIgnored public var saveMessageKeys: @MainActor () async -> Bool = { true }
  @ObservationIgnored public var logOutWithoutSavingKeys: (@MainActor () async -> Bool)?
  public private(set) var logOutProgress: String?
  /// How chats show room events (Flutter Chat settings); every change is saved on this device at once.
  public var chatDisplay: ChatDisplaySettings {
    didSet { if chatDisplay != oldValue { chatDisplayStore?.save(chatDisplay) } }
  }
  public var mediaAutoDownload: MediaAutoDownload? {
    didSet {
      if let mediaAutoDownload { dataSaver?.autoDownload = mediaAutoDownload }
    }
  }
  public var mediaQuality: MediaQuality? {
    didSet {
      if let mediaQuality { dataSaver?.mediaQuality = mediaQuality }
    }
  }
  @ObservationIgnored private let dataSaver: DataSaver?
  /// Face ID, Touch ID or the passcode when the app opens; `nil` hides it.
  @ObservationIgnored public let appLock: (any AppLockSettings)?
  /// Where the chat display settings are kept; `nil` hides the Chat page.
  @ObservationIgnored private let chatDisplayStore: (any ChatDisplaySettingsStore)?

  public var deleteAccount: DeleteAccountViewModel?
  public var help: HelpViewModel?
  public var notificationSchedule: NotificationScheduleViewModel?
  public var usageAnalytics: UsageAnalyticsViewModel?
  public var appGrid: AppGridViewModel?
  public var widgets: (any WidgetSettings)?
  @ObservationIgnored private let repository: any AccountSettingsRepository
  @ObservationIgnored private let logOutAction: @MainActor () async -> Bool

  public init(
    userId: String, repository: any AccountSettingsRepository,
    media: (any MediaRepository)? = nil,
    verification: VerificationViewModel? = nil, devices: DevicesViewModel? = nil,
    chatDisplay: (any ChatDisplaySettingsStore)? = nil,
    appLock: (any AppLockSettings)? = nil, dataSaver: DataSaver? = nil,
    logOut: @escaping @MainActor () async -> Bool
  ) {
    self.appLock = appLock
    self.dataSaver = dataSaver
    mediaAutoDownload = dataSaver?.autoDownload
    mediaQuality = dataSaver?.mediaQuality
    self.chatDisplayStore = chatDisplay
    self.chatDisplay = chatDisplay?.load() ?? ChatDisplaySettings()
    self.verification = verification
    self.devices = devices
    self.userId = userId
    self.personalQR = PersonalQRViewModel(userId: userId)
    self.displayName = Self.localpart(of: userId)
    self.repository = repository
    self.media = media
    self.logOutAction = logOut
  }

  /// Whether Settings lists the Chat page.
  public var hasChatPage: Bool { chatDisplayStore != nil }

  /// Loads the user's picture as data, for the avatar.
  public func picture(_ reference: MediaReference) async -> Data? {
    try? await media?.thumbnail(reference, width: 192, height: 192)
  }

  /// The pauses before each new try when the profile cannot be read; the user id's localpart is shown meanwhile.
  @ObservationIgnored var profileRetryDelays: [Duration] = [.seconds(1), .seconds(3)]

  public func load() async {
    async let name: Void = refreshDisplayName()
    avatar = await repository.avatar()
    directMode = await repository.defaultNotificationMode(isDirect: true)
    groupMode = await repository.defaultNotificationMode(isDirect: false)
    doNotDisturb = await repository.isDoNotDisturbOn()
    statusMessage = await repository.statusMessage()
    recoveryStatus = await repository.recoveryStatus()
    await name
  }

  /// Reads the display name from the server again, so a rename made on another client shows. A failed read is tried
  /// again after each of `profileRetryDelays`; if every try fails, the name shown stays. A profile without a name shows
  /// the localpart.
  public func refreshDisplayName() async {
    for delay in [Duration.zero] + profileRetryDelays {
      if delay > .zero {
        try? await Task.sleep(for: delay)
        if Task.isCancelled { return }
      }
      do {
        displayName = try await repository.displayName() ?? Self.localpart(of: userId)
        return
      } catch {}
    }
  }

  /// The people the user blocked; `nil` until loaded.
  public private(set) var blockedUsers: [BlockedUser]?

  public func loadBlockedUsers() async {
    do {
      blockedUsers = try await repository.blockedUsers()
    } catch {
      blockedUsers = []
      errorMessage = localized("Could not load the blocked people.")
    }
  }

  /// Unblocks someone and takes them off the list.
  public func unblock(_ user: BlockedUser) async {
    errorMessage = nil
    do {
      try await repository.unblock(userId: user.id)
      withAnimation { blockedUsers?.removeAll { $0.id == user.id } }
    } catch {
      errorMessage = localized("Could not unblock \(user.name). Please try again.")
    }
  }

  /// A new picture is uploading.
  public private(set) var isUpdatingPicture = false

  /// Makes a prepared picture the user's avatar (Flutter `settings_profile`), then shows the new one.
  public func setPicture(_ picture: PreparedPicture) async {
    guard !isUpdatingPicture else { return }
    isUpdatingPicture = true
    defer { isUpdatingPicture = false }
    errorMessage = nil
    do {
      try await repository.setAvatar(
        PictureUpload(
          data: picture.jpeg, mimeType: "image/jpeg", width: picture.side, height: picture.side))
      avatar = await repository.avatar()
    } catch {
      errorMessage = localized("Could not change your picture. Please try again.")
    }
  }

  /// Removes the user's avatar; others see the initial.
  public func removePicture() async {
    guard !isUpdatingPicture else { return }
    isUpdatingPicture = true
    defer { isUpdatingPicture = false }
    errorMessage = nil
    do {
      try await repository.removeAvatar()
      avatar = nil
    } catch {
      errorMessage = localized("Could not remove your picture. Please try again.")
    }
  }

  /// Changes the display name others see; an empty name is refused. Returns whether it worked.
  @discardableResult
  public func rename(to name: String) async -> Bool {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, !isWorking else { return false }
    isWorking = true
    defer { isWorking = false }
    errorMessage = nil
    do {
      try await repository.setDisplayName(name)
      displayName = name
      return true
    } catch {
      errorMessage = localized("Could not change your name. Please try again.")
      return false
    }
  }

  /// The e-mail addresses and phone numbers of the account; `nil` until loaded.
  public private(set) var linkedAddresses: [LinkedAddress]?

  /// Whether the server lets the user add and remove them.
  public private(set) var canChangeLinkedAddresses = false

  public func loadLinkedAddresses() async {
    async let canChange = repository.canChangeLinkedAddresses()
    linkedAddresses = await repository.linkedAddresses()
    canChangeLinkedAddresses = await canChange
  }

  public private(set) var pendingEmail: PendingEmailLink?
  public private(set) var pendingPhone: PendingPhoneLink?
  public private(set) var linkChallenge: DeviceAuthChallenge?
  public private(set) var emailNotConfirmed = false
  public private(set) var phoneCodeRejected = false
  public private(set) var isChangingAddresses = false
  @ObservationIgnored public var regionCode: String? = Locale.current.region?.identifier
  @ObservationIgnored private var linkAuth: DeviceAuth?

  public func addEmail(_ email: String) async {
    let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !email.isEmpty, !isChangingAddresses else { return }
    cancelLinking()
    errorMessage = nil
    isChangingAddresses = true
    defer { isChangingAddresses = false }
    do {
      pendingEmail = try await repository.sendEmailConfirmation(to: email)
    } catch .addressInUse {
      errorMessage = localized("This e-mail is already used by another account.")
    } catch {
      errorMessage = localized("Could not send the confirmation e-mail. Please try again.")
    }
  }

  public func addPhone(_ number: String) async {
    let number = number.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !number.isEmpty, !isChangingAddresses else { return }
    cancelLinking()
    errorMessage = nil
    isChangingAddresses = true
    defer { isChangingAddresses = false }
    do {
      pendingPhone = try await repository.sendPhoneConfirmation(to: number, regionCode: regionCode)
    } catch .addressInUse {
      errorMessage = localized("This phone number is already used by another account.")
    } catch .phoneNotSupported {
      errorMessage =
        localized(
          "This phone number cannot be added. Check the number, with its country code, or ask your server's administrator."
        )
    } catch {
      errorMessage = localized("Could not send the code. Please try again.")
    }
  }

  public func submitPhoneCode(_ code: String) async {
    guard let pending = pendingPhone, !isChangingAddresses,
      !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return }
    errorMessage = nil
    isChangingAddresses = true
    do {
      try await repository.confirmPhone(pending, code: code)
    } catch .wrongCode {
      isChangingAddresses = false
      phoneCodeRejected = true
      return
    } catch {
      isChangingAddresses = false
      cancelLinking()
      errorMessage = localized("Could not check the code. Please try again.")
      return
    }
    isChangingAddresses = false
    phoneCodeRejected = false
    await link(auth: nil, isNewConfirmation: false)
  }

  public func finishLinkingEmail() async {
    await link(auth: linkAuth, isNewConfirmation: false)
  }

  public func confirmLinking(password: String? = nil) async {
    guard let challenge = linkChallenge else { return }
    linkChallenge = nil
    let auth: DeviceAuth =
      if let password { .password(password, session: challenge.session) } else {
        .confirmedOnWeb(session: challenge.session)
      }
    await link(auth: auth, isNewConfirmation: true)
  }

  public func cancelLinking() {
    pendingEmail = nil
    pendingPhone = nil
    linkChallenge = nil
    emailNotConfirmed = false
    phoneCodeRejected = false
    linkAuth = nil
  }

  private func link(auth: DeviceAuth?, isNewConfirmation: Bool) async {
    guard pendingEmail != nil || pendingPhone != nil, !isChangingAddresses else { return }
    let isPhone = pendingPhone != nil
    errorMessage = nil
    isChangingAddresses = true
    defer { isChangingAddresses = false }
    do {
      var answer: DeviceAuthChallenge?
      if let pending = pendingEmail {
        answer = try await repository.linkEmail(pending, auth: auth)
      } else if let pending = pendingPhone {
        answer = try await repository.linkPhone(pending, auth: auth)
      }
      guard let challenge = answer else {
        cancelLinking()
        linkedAddresses = await repository.linkedAddresses()
        return
      }
      if isNewConfirmation || (challenge.webURL == nil && !challenge.acceptsPassword) {
        cancelLinking()
        errorMessage = localized("Could not confirm it is you. Please try again.")
      } else {
        emailNotConfirmed = false
        linkChallenge = challenge
      }
    } catch .addressNotConfirmed where pendingEmail != nil {
      linkAuth = auth
      emailNotConfirmed = true
    } catch .addressInUse {
      cancelLinking()
      errorMessage =
        isPhone
        ? localized("This phone number is already used by another account.")
        : localized("This e-mail is already used by another account.")
    } catch {
      cancelLinking()
      errorMessage =
        isPhone
        ? localized("Could not add the phone number. Please try again.")
        : localized("Could not add the e-mail. Please try again.")
    }
  }

  /// Unlinks an e-mail or phone; it leaves the list once the server agrees.
  public func removeLinkedAddress(_ address: LinkedAddress) async {
    guard !isChangingAddresses else { return }
    errorMessage = nil
    isChangingAddresses = true
    defer { isChangingAddresses = false }
    do {
      try await repository.removeLinkedAddress(address)
      linkedAddresses?.removeAll { $0 == address }
    } catch {
      errorMessage = localized("Could not remove \(address.address). Please try again.")
    }
  }

  /// Who sees the e-mail and phone; `nil` until ToM answers, and then the choice is not offered.
  public private(set) var contactsVisibility: ContactsVisibility?

  public func loadContactsVisibility() async {
    contactsVisibility = await repository.contactsVisibility()
  }

  /// Saves the choice; the picker shows it at once and goes back if the server refuses.
  public func setContactsVisibility(_ visibility: ContactsVisibility) async {
    let previous = contactsVisibility
    contactsVisibility = visibility
    errorMessage = nil
    do {
      try await repository.setContactsVisibility(visibility)
    } catch {
      contactsVisibility = previous
      errorMessage = localized("Could not change who sees your e-mail and phone.")
    }
  }

  /// The cached messages and media on the device, in bytes; `nil` until read or when unknown.
  public private(set) var cacheSize: Int?
  public private(set) var isClearingCache = false

  public func loadCacheSize() async {
    cacheSize = await repository.cacheSize()
  }

  public struct ClearPrompt: Equatable {
    public let lost: UnsentWork?
    public var isOffline = false

    public var losesNothing: Bool { lost?.isEmpty == true }
  }

  public private(set) var clearPrompt: ClearPrompt?
  @ObservationIgnored public var isInCall: @MainActor @Sendable () -> Bool = { false }

  public func askToClearCache() async {
    guard !isClearingCache, mayClearCache() else { return }
    isClearingCache = true
    defer { isClearingCache = false }
    clearPrompt = await currentPrompt()
  }

  private func currentPrompt() async -> ClearPrompt {
    ClearPrompt(lost: await repository.unsentWork(), isOffline: await repository.isOffline())
  }

  public func cancelClearingCache() {
    clearPrompt = nil
  }

  private func mayClearCache() -> Bool {
    errorMessage = nil
    guard !isInCall() else {
      errorMessage = localized("End the call before clearing the cache.")
      return false
    }
    return true
  }

  public func clearCache() async {
    let agreed = clearPrompt
    clearPrompt = nil
    guard !isClearingCache, mayClearCache() else { return }
    isClearingCache = true
    defer { isClearingCache = false }
    let current = await currentPrompt()
    guard current.losesNothing || current.lost == agreed?.lost && agreed != nil else {
      clearPrompt = current
      return
    }
    do throws(SettingsError) {
      try await repository.clearCache(unless: { [isInCall] in await isInCall() })
      cacheSize = await repository.cacheSize()
    } catch {
      errorMessage =
        switch error {
        case .inCall: localized("End the call before clearing the cache.")
        case .syncStillRunning:
          localized("Syncing did not stop, so nothing was cleared. Please try again.")
        default: localized("Could not clear the cache. Please try again.")
        }
    }
  }

  public var meetingReminders: (any MeetingReminderSettings)? {
    didSet { meetingReminderLead = meetingReminders?.lead }
  }
  public private(set) var meetingReminderLead: MeetingReminderLead?

  public func setMeetingReminderLead(_ lead: MeetingReminderLead) async {
    guard let meetingReminders else { return }
    meetingReminderLead = lead
    await meetingReminders.setLead(lead)
  }

  static func title(of lead: MeetingReminderLead) -> String {
    lead == .off ? localized("Off") : localized("\(lead.rawValue) minutes before")
  }

  public var mediaPreviews: (any MediaPreviewRepository)? {
    didSet { mediaPreviewConfig = mediaPreviews?.lastKnown() }
  }
  public private(set) var mediaPreviewConfig: MediaPreviewConfig?
  public private(set) var mediaPreviewError: String?

  public func followMediaPreviews() async {
    guard let mediaPreviews else { return }
    for await config in await mediaPreviews.changes() { mediaPreviewConfig = config }
  }

  public func setMediaPreviews(_ previews: MediaPreviews) async {
    await changeMediaPreviews { config in
      config.previews = previews
    } save: { repository throws(SettingsError) in
      try await repository.setPreviews(previews)
    }
  }

  public func setShowsInviteAvatars(_ shows: Bool) async {
    await changeMediaPreviews { config in
      config.showsInviteAvatars = shows
    } save: { repository throws(SettingsError) in
      try await repository.setShowsInviteAvatars(shows)
    }
  }

  private func changeMediaPreviews(
    _ edit: (inout MediaPreviewConfig) -> Void,
    save: @MainActor (any MediaPreviewRepository) async throws(SettingsError) -> Void
  ) async {
    guard let mediaPreviews, let previous = mediaPreviewConfig else { return }
    var next = previous
    edit(&next)
    mediaPreviewConfig = next
    mediaPreviewError = nil
    do throws(SettingsError) {
      try await save(mediaPreviews)
    } catch {
      mediaPreviewConfig = mediaPreviews.lastKnown() ?? previous
      mediaPreviewError = localized("Could not change the media setting. Please try again.")
    }
  }

  public var activitySharing: (any ActivitySharingRepository)?
  public private(set) var sharesActivity: Bool?
  public private(set) var activitySharingError: String?
  public private(set) var isLoadingActivitySharing = true
  private var savedSharing: Bool?
  private var sharingChoices = 0
  private var sharingWrite: Task<Void, Never>?

  public func loadActivitySharing() async {
    await sharingWrite?.value
    let choices = sharingChoices
    let value = await activitySharing?.sharesActivity()
    guard choices == sharingChoices else { return }
    savedSharing = value
    sharesActivity = value
    isLoadingActivitySharing = false
  }

  public func setSharesActivity(_ shares: Bool) async {
    guard let activitySharing, sharesActivity != nil else { return }
    sharesActivity = shares
    activitySharingError = nil
    sharingChoices += 1
    let choice = sharingChoices
    let previous = sharingWrite
    let write = Task {
      await previous?.value
      guard choice == sharingChoices else { return }
      do throws(SettingsError) {
        try await activitySharing.setSharesActivity(shares)
        savedSharing = shares
      } catch {
        guard choice == sharingChoices else { return }
        sharesActivity = savedSharing
        activitySharingError = localized("Could not change the privacy setting. Please try again.")
      }
    }
    sharingWrite = write
    await write.value
  }

  public private(set) var mediaRetention: MediaRetention?

  public func loadMediaRetention() async {
    mediaRetention = await repository.mediaRetention()
  }

  public func setMediaRetention(_ retention: MediaRetention) async {
    let previous = mediaRetention
    mediaRetention = retention
    errorMessage = nil
    do {
      try await repository.setMediaRetention(retention)
    } catch {
      mediaRetention = previous
      errorMessage = localized("Could not change how long media is kept. Please try again.")
    }
  }

  /// The status message others see on the user's profile.
  public private(set) var statusMessage: String?

  public func setStatusMessage(_ text: String) async {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let previous = statusMessage
    statusMessage = trimmed.isEmpty ? nil : trimmed
    do {
      try await repository.setStatusMessage(trimmed)
    } catch {
      statusMessage = previous
      errorMessage = localized("Could not change your status. Please try again.")
    }
  }

  /// Every notification of the account is off.
  public private(set) var doNotDisturb = false

  public func setDoNotDisturb(_ on: Bool) async {
    let previous = doNotDisturb
    doNotDisturb = on
    do {
      try await repository.setDoNotDisturb(on)
    } catch {
      doNotDisturb = previous
      errorMessage = localized("Could not change Do Not Disturb. Please try again.")
    }
  }

  public func setNotificationMode(_ mode: NotificationMode, isDirect: Bool) async {
    let previous = isDirect ? directMode : groupMode
    if isDirect { directMode = mode } else { groupMode = mode }
    do {
      try await repository.setDefaultNotificationMode(mode, isDirect: isDirect)
    } catch {
      if isDirect { directMode = previous } else { groupMode = previous }
      errorMessage = localized("Could not change the notifications. Please try again.")
    }
  }

  /// Restores the keys with the recovery key the user typed.
  public func recover(with key: String) async {
    guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !isWorking else { return }
    isWorking = true
    defer { isWorking = false }
    errorMessage = nil
    do {
      try await repository.recover(recoveryKey: key)
      didRecover = await repository.isDeviceVerified()
      if !didRecover {
        errorMessage = localized(
          "The recovery key was accepted, but this device is still not verified. Verify it with another device."
        )
      }
      recoveryStatus = await repository.recoveryStatus()
      NotificationCenter.default.post(name: .encryptionKeysImported, object: nil)
    } catch .wrongRecoveryKey {
      errorMessage = localized("Wrong recovery key")
    } catch {
      errorMessage = localized("Oops, something went wrong…")
    }
  }

  /// Sets up chat backup and shows the new recovery key.
  public func enableRecovery() async {
    guard !isWorking else { return }
    isWorking = true
    defer { isWorking = false }
    errorMessage = nil
    do {
      newRecoveryKey = try await repository.enableRecovery()
      recoveryStatus = await repository.recoveryStatus()
    } catch {
      errorMessage = localized("Could not set up the chat backup. Please try again.")
    }
  }

  public func dismissNewRecoveryKey() { newRecoveryKey = nil }

  /// What the identity reset under way waits for; `nil` when none is.
  public private(set) var identityReset: IdentityResetStep?
  public private(set) var didResetIdentity = false

  public func startIdentityReset() async {
    guard !isWorking else { return }
    isWorking = true
    defer { isWorking = false }
    errorMessage = nil
    do {
      let step = try await repository.startIdentityReset()
      if step == .done { await identityWasReset() } else { identityReset = step }
    } catch {
      errorMessage = localized("Could not reset your identity. Please try again.")
    }
  }

  /// Sends the password, or after the web page, finishes the reset.
  public func finishIdentityReset(password: String? = nil) async {
    guard identityReset != nil, !isWorking else { return }
    isWorking = true
    defer { isWorking = false }
    do {
      try await repository.finishIdentityReset(password: password)
      identityReset = nil
      await identityWasReset()
    } catch {
      errorMessage =
        password == nil
        ? localized("The reset was not approved. Please try again.")
        : localized("Wrong password, or the reset failed.")
    }
  }

  public func cancelIdentityReset() async {
    identityReset = nil
    await repository.cancelIdentityReset()
  }

  private func identityWasReset() async {
    didResetIdentity = true
    recoveryStatus = await repository.recoveryStatus()
    await verification?.refreshState()
  }

  public func logOut() async {
    await runLogOut(savingKeys: true)
  }

  public func logOutWithoutKeys() async {
    await runLogOut(savingKeys: false)
  }

  private func runLogOut(savingKeys: Bool) async {
    guard !isLoggingOut else { return }
    isLoggingOut = true
    defer {
      isLoggingOut = false
      logOutProgress = nil
    }
    errorMessage = nil
    var action = logOutAction
    if savingKeys {
      logOutProgress =
        await repository.savesKeysOnLogOut()
        ? localized("Saving your message keys…") : localized("Logging out…")
      guard await saveMessageKeys() else {
        asksToLogOutWithoutKeys = true
        return
      }
    } else {
      logOutProgress = localized("Logging out…")
      action = logOutWithoutSavingKeys ?? logOutAction
    }
    if await !action() { errorMessage = localized("Could not log out. Please try again.") }
  }

  public static func title(of mode: NotificationMode) -> String {
    switch mode {
    case .allMessages: localized("All messages")
    case .mentionsAndKeywords: localized("Mentions and keywords")
    case .mute: localized("Mute")
    }
  }

  /// `@alice:example.org` shows "alice" until the profile is loaded.
  static func localpart(of userId: String) -> String {
    let localpart = userId.dropFirst(userId.hasPrefix("@") ? 1 : 0).split(separator: ":").first
    return localpart.map(String.init) ?? userId
  }

  /// The app's version, as About shows it.
  public static var appVersion: String {
    let info = Bundle.main.infoDictionary
    let version = info?["CFBundleShortVersionString"] as? String ?? "?"
    let build = info?["CFBundleVersion"] as? String ?? "?"
    return "\(version) (\(build))"
  }
}
