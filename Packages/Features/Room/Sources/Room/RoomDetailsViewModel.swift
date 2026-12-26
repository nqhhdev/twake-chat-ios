import DesignSystem
import Domain
import Foundation
import Observation
import SwiftUI

/// The chat details, as the Flutter app's `chat_details` page: the room's avatar, name, description and address,
/// whether it is encrypted, its members, and Leave. Leaving asks first, as the Flutter app does, then closes the chat.
@MainActor @Observable
public final class RoomDetailsViewModel {
  public enum State: Equatable {
    case loading
    case loaded(RoomDetails)
    case failed(String)
  }

  public let roomId: String
  private struct PendingHistory {
    let value: RoomDetails.HistoryVisibility
    let replaced: Set<RoomDetails.HistoryVisibility>
  }

  public private(set) var state: State = .loading {
    didSet {
      reconcileHistory()
      if case .loaded(let details) = state { meetings?.canManage = details.canManageMeetings }
    }
  }
  private var pendingHistory: PendingHistory?
  public private(set) var isChangingHistory = false
  public private(set) var historyError: String?
  public var historyToConfirm: RoomDetails.HistoryVisibility?
  public private(set) var members: [RoomMember] = [] {
    didSet {
      guard members != oldValue else { return }
      directory = nil
      filterMembers()
    }
  }
  public private(set) var filteredMembers: [RoomMember] = []
  @ObservationIgnored private(set) var directory: MemberDirectory?
  @ObservationIgnored private var hasAllMembers = false
  @ObservationIgnored var reloadClock: any Clock<Duration> = ContinuousClock()
  @ObservationIgnored private var memberLoads = LoadOrder()
  @ObservationIgnored private var detailsLoads = LoadOrder()
  public private(set) var isLeaving = false
  public var leaveWarning: LeaveWarning?
  public private(set) var isCheckingLeave = false
  @ObservationIgnored private var leaveCheck = 0
  public private(set) var errorMessage: String?
  public var memberQuery = "" {
    didSet { filterMembers() }
  }
  public private(set) var roomReportSupport = ReportSupport.unknown
  public private(set) var personReportSupport = ReportSupport.unknown
  /// The room's notification mode, and whether it follows the account's default.
  public private(set) var notificationMode: NotificationMode?
  public private(set) var followsDefault = true

  @ObservationIgnored private let repository: any RoomDetailsRepository

  /// The status message `userId` set, for their profile.
  public func statusMessage(of userId: String) async -> String? {
    await repository.statusMessage(of: userId)
  }

  /// The group chats shared with `userId`, for their profile.
  public func roomsInCommon(with userId: String) async -> [RoomInCommon] {
    await repository.roomsInCommon(with: userId)
  }
  @ObservationIgnored private let onLeft: @MainActor () -> Void
  /// The app's people picker for inviting into this room (ADR 0005: the Room feature does not know People); `nil` hides
  /// "Add people". The closure it is given runs once people were invited.
  @ObservationIgnored public let invitePeople: InvitePeople?
  /// Loads the room's and members' pictures; `nil` shows initials.
  @ObservationIgnored let media: (any MediaRepository)?
  /// Makes a timeline of one kind of message of this room, for the Media, Files and Links tabs; `nil` hides them.
  @ObservationIgnored private let contentTimeline: ContentTimeline?
  @ObservationIgnored var mediaGate = MediaGate()
  /// Opens the direct chat with a user, found or created by the app (ADR 0005); returns whether it worked. `nil`
  /// hides Message on a member's profile.
  @ObservationIgnored let openDirectChat: (@MainActor (String) async -> Bool)?
  @ObservationIgnored private var personCall: Task<Void, Never>?
  @ObservationIgnored var personVerification: (any PersonVerification)?
  /// Blocks a user everywhere (Matrix ignore); `nil` hides Block on a member's profile.
  @ObservationIgnored private let blockUser: (@MainActor (String) async -> Bool)?
  public private(set) var isSaving = false
  public private(set) var channel: ChannelSettings?
  @ObservationIgnored public var onGifsChanged: (@MainActor (Bool) -> Void)?
  public private(set) var isChangingChannel = false
  public var isConfirmingPublicPage = false

  @ObservationIgnored public private(set) lazy var publication = RoomPublicationViewModel(
    repository: repository, roomId: roomId
  ) { [weak self] in await self?.load() }

  @ObservationIgnored public private(set) lazy var spaceAccess = SpaceAccessViewModel(
    repository: repository, roomId: roomId
  ) { [weak self] in await self?.load() }

  public init(
    roomId: String, repository: any RoomDetailsRepository, onLeft: @escaping @MainActor () -> Void,
    invitePeople: InvitePeople? = nil, media: (any MediaRepository)? = nil,
    contentTimeline: ContentTimeline? = nil,
    openDirectChat: (@MainActor (String) async -> Bool)? = nil,
    block: (@MainActor (String) async -> Bool)? = nil,
    joinRequests: JoinRequestsViewModel? = nil
  ) {
    self.openDirectChat = openDirectChat
    self.blockUser = block
    self.roomId = roomId
    self.repository = repository
    self.onLeft = onLeft
    self.invitePeople = invitePeople
    self.media = media
    self.contentTimeline = contentTimeline
    self.joinRequests = joinRequests
  }

  public let joinRequests: JoinRequestsViewModel?

  @ObservationIgnored public private(set) lazy var meetings: RoomMeetingsViewModel? = repository
    .roomMeetings.map { RoomMeetingsViewModel(repository: $0, roomId: roomId) }

  func rolesModel() -> RoomRolesViewModel {
    RoomRolesViewModel(repository: repository, roomId: roomId, members: members)
  }

  /// Whether the Media, Files and Links tabs show.
  public var hasContentTabs: Bool { contentTimeline != nil && media != nil }

  /// The tab listing one kind of message of this room.
  public func content(_ kind: RoomContentKind) -> RoomContentViewModel? {
    guard let contentTimeline, let media else { return nil }
    let content = RoomContentViewModel(
      kind: kind, repository: contentTimeline(kind), media: media)
    content.mediaGate = mediaGate
    return content
  }

  /// Loads a picture as data, for an avatar.
  func picture(_ reference: MediaReference) async -> Data? {
    try? await media?.thumbnail(reference, width: 192, height: 192)
  }

  /// The room's picture as last loaded, or `nil`.
  var loadedAvatar: MediaReference? {
    if case .loaded(let details) = state { details.avatar } else { nil }
  }

  /// A new room picture is uploading.
  public private(set) var isUpdatingPicture = false

  /// Makes a prepared picture the room's avatar (Flutter `chat_details_edit`), then shows the room as it is now.
  public func setPicture(_ picture: PreparedPicture) async {
    await changePicture(failure: localized("Could not change the chat picture. Please try again."))
    {
      [repository, roomId] in
      try await repository.setAvatar(
        PictureUpload(
          data: picture.jpeg, mimeType: "image/jpeg", width: picture.side, height: picture.side),
        roomId: roomId)
    }
  }

  /// Removes the room's avatar; the chat shows its initial.
  public func removePicture() async {
    await changePicture(failure: localized("Could not remove the chat picture. Please try again."))
    {
      [repository, roomId] in try await repository.removeAvatar(roomId: roomId)
    }
  }

  private func changePicture(
    failure: String, _ change: @escaping () async throws -> Void
  ) async {
    guard !isUpdatingPicture else { return }
    isUpdatingPicture = true
    defer { isUpdatingPicture = false }
    errorMessage = nil
    do {
      try await change()
      await reloadDetails()
    } catch {
      errorMessage = failure
    }
  }

  /// Saves a new name and topic, only what changed, then shows the room as it is now. Returns whether it worked.
  @discardableResult
  public func save(name: String, topic: String) async -> Bool {
    guard case .loaded(let details) = state, !isSaving else { return false }
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let topic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else {
      errorMessage = localized("The name cannot be empty.")
      return false
    }
    isSaving = true
    defer { isSaving = false }
    errorMessage = nil
    do {
      if name != details.name { try await repository.rename(name, roomId: roomId) }
      if topic != (details.topic ?? "") { try await repository.setTopic(topic, roomId: roomId) }
    } catch {
      errorMessage = localized("Could not save the changes. Please try again.")
      return false
    }
    await load()
    return true
  }

  public func followChanges(settle: Duration = .milliseconds(300)) async {
    let (infoChanges, infoChanged) = AsyncStream<Void>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    async let info: Void = followInfo(infoChanges, settle: settle)
    let memberReload = Debounce(settle: settle, clock: reloadClock)
    for await change in await repository.changes(roomId: roomId) {
      switch change {
      case .info:
        infoChanged.yield()
      case .members:
        memberReload { [weak self] in await self?.reloadLiveMembers() }
      }
    }
    infoChanged.finish()
    await info
    await memberReload.finish()
  }

  private func followInfo(_ changes: AsyncStream<Void>, settle: Duration) async {
    for await _ in changes {
      guard case .loaded = state else { continue }
      await reloadDetails()
      if !isChangingChannel { await loadChannel() }
      try? await reloadClock.sleep(for: settle)
      if Task.isCancelled { return }
    }
  }

  private func reloadDetails() async {
    let load = detailsLoads.start()
    guard let details = try? await repository.details(roomId: roomId), detailsLoads.accepts(load)
    else { return }
    state = .loaded(details)
  }

  private func reloadLiveMembers() async {
    guard case .loaded = state else { return }
    guard hasAllMembers else { return await reloadMembers() }
    let load = memberLoads.start()
    guard let loaded = try? await repository.membersNoSync(roomId: roomId),
      memberLoads.accepts(load)
    else { return }
    members = loaded
  }

  private func reloadMembers() async {
    let load = memberLoads.start()
    guard let loaded = try? await repository.members(roomId: roomId) else { return }
    hasAllMembers = true
    if memberLoads.accepts(load) { members = loaded }
  }

  public func load() async {
    let load = detailsLoads.start()
    do {
      let details = try await repository.details(roomId: roomId)
      if detailsLoads.accepts(load) { state = .loaded(details) }
    } catch {
      state = .failed(localized("Could not load the chat details."))
      return
    }
    await reloadMembers()
    await loadChannel()
    if let current = try? await repository.notificationMode(roomId: roomId) {
      notificationMode = current.mode
      followsDefault = current.isDefault
    }
    await loadReportSupport()
  }

  /// Sets the room's own mode, or the account default with `nil`; goes back on failure.
  public func setNotificationMode(_ mode: NotificationMode?) async {
    let previous = (notificationMode, followsDefault)
    if let mode {
      notificationMode = mode
      followsDefault = false
    } else {
      followsDefault = true
    }
    do {
      try await repository.setNotificationMode(mode, roomId: roomId)
      if mode == nil, let current = try? await repository.notificationMode(roomId: roomId) {
        notificationMode = current.mode
      }
    } catch {
      (notificationMode, followsDefault) = previous
      errorMessage = localized("Could not change the notifications. Please try again.")
    }
  }

  private func filterMembers() {
    let query = memberQuery.trimmingCharacters(in: .whitespaces)
    guard !query.isEmpty else {
      filteredMembers = members
      return
    }
    let built = directory ?? MemberDirectory(members)
    directory = built
    filteredMembers = built.search(query)
  }

  /// The people banned from the room; `nil` until loaded.
  public private(set) var banned: [RoomMember]?

  public func loadBanned() async {
    banned = (try? await repository.banned(roomId: roomId)) ?? []
  }

  /// Bans a member (Flutter `removed`): they are removed and kept out. Returns whether it worked.
  @discardableResult
  public func ban(_ member: RoomMember) async -> Bool {
    guard member.canBeBanned else { return false }
    return await change(localized("Could not ban \(member.name). Please try again.")) {
      [repository, roomId] in try await repository.ban(userId: member.id, roomId: roomId)
    }
  }

  /// Lets a banned person back.
  @discardableResult
  public func unban(_ member: RoomMember) async -> Bool {
    let done = await change(localized("Could not unban \(member.name). Please try again.")) {
      [repository, roomId] in try await repository.unban(userId: member.id, roomId: roomId)
    }
    if done { withAnimation { banned?.removeAll { $0.id == member.id } } }
    return done
  }

  /// Gives a member a role among those the user may give (Flutter `assign_roles`).
  @discardableResult
  public func setRole(_ role: RoomMember.Role, for member: RoomMember) async -> Bool {
    guard member.assignableRoles.contains(role), role != member.role else { return false }
    return await change(localized("Could not change the role of \(member.name). Please try again."))
    {
      [repository, roomId] in
      try await repository.setRole(role, userId: member.id, roomId: roomId)
    }
  }

  public func loadChannel() async {
    guard case .loaded(let details) = state, !details.isDirect else {
      channel = nil
      return
    }
    var loaded = await repository.channelSettings(roomId: roomId)
    if loaded?.publicPage != nil, loaded?.publicPage?.isEnabled == nil {
      loaded?.publicPage?.isEnabled = channel?.publicPage?.isEnabled
    }
    channel = loaded
  }

  public func setGifs(_ enabled: Bool) async {
    guard let current = channel, current.isOwner, current.gifsEnabled != enabled,
      !isChangingChannel
    else { return }
    let previous = channel
    channel?.gifsEnabled = enabled
    isChangingChannel = true
    defer { isChangingChannel = false }
    errorMessage = nil
    do {
      try await repository.setGifs(enabled, roomId: roomId)
      onGifsChanged?(enabled)
      await loadChannel()
    } catch {
      channel = previous
      errorMessage = localized("Could not change the GIFs of this chat. Please try again.")
    }
  }

  public func setPublicPage(_ enabled: Bool) async {
    guard let page = channel?.publicPage, page.showsSwitch, page.isEnabled != enabled,
      !enabled || page.link != nil, !isChangingChannel
    else { return }
    let previous = channel
    channel?.publicPage?.isEnabled = enabled
    isChangingChannel = true
    defer { isChangingChannel = false }
    errorMessage = nil
    do {
      try await repository.setPublicPage(enabled, roomId: roomId)
      await loadChannel()
    } catch {
      channel = previous
      errorMessage = localized(
        "Could not change the public web page of this channel. Please try again.")
    }
  }

  /// Changes who can join (Flutter `room_access`). Public is refused for an encrypted room that is not public
  /// already, as the Flutter app does.
  public func setJoinRule(_ rule: RoomDetails.JoinRule) async {
    guard case .loaded(let details) = state, details.canChangeAccess, rule != details.joinRule
    else { return }
    if rule == .public, details.isEncrypted { return }
    await change(localized("Could not change who can join. Please try again.")) {
      [repository, roomId] in
      try await repository.setJoinRule(rule, roomId: roomId)
    }
  }

  public var shownHistory: RoomDetails.HistoryVisibility? {
    guard case .loaded(let details) = state else { return nil }
    return pendingHistory?.value ?? details.historyVisibility
  }

  public func chooseHistory(_ visibility: RoomDetails.HistoryVisibility) async {
    guard let current = changeableHistory(to: visibility) else { return }
    if visibility.opensFurther(than: current) {
      historyToConfirm = visibility
    } else {
      await changeHistory(to: visibility)
    }
  }

  public func confirmHistory(_ visibility: RoomDetails.HistoryVisibility) async {
    historyToConfirm = nil
    await changeHistory(to: visibility)
  }

  private func changeableHistory(to visibility: RoomDetails.HistoryVisibility)
    -> RoomDetails.HistoryVisibility?
  {
    guard case .loaded(let details) = state, details.canChangeHistoryVisibility,
      !details.isDirect, !isChangingHistory, let current = shownHistory, current != visibility
    else { return nil }
    if case .unknown = current { return nil }
    if case .unknown = visibility { return nil }
    if visibility == .worldReadable, details.isEncrypted { return nil }
    return current
  }

  private func changeHistory(to visibility: RoomDetails.HistoryVisibility) async {
    guard changeableHistory(to: visibility) != nil, case .loaded(let details) = state else {
      return
    }
    let before = pendingHistory
    var replaced = before?.replaced ?? []
    replaced.insert(details.historyVisibility)
    if let before { replaced.insert(before.value) }
    replaced.remove(visibility)
    pendingHistory = PendingHistory(value: visibility, replaced: replaced)
    isChangingHistory = true
    defer { isChangingHistory = false }
    historyError = nil
    do {
      try await repository.setHistoryVisibility(visibility, roomId: roomId)
    } catch {
      if pendingHistory?.value == visibility {
        pendingHistory = before
        reconcileHistory()
      }
      historyError = localized("Could not change who can read the history. Please try again.")
      return
    }
    await reloadDetails()
  }

  private func reconcileHistory() {
    guard case .loaded(let details) = state, let pending = pendingHistory,
      !pending.replaced.contains(details.historyVisibility)
    else { return }
    pendingHistory = nil
  }

  /// Turns encryption on for good.
  public func enableEncryption() async {
    guard case .loaded(let details) = state, details.canEnableEncryption else { return }
    await change(localized("Could not turn on encryption. Please try again.")) {
      [repository, roomId] in
      try await repository.enableEncryption(roomId: roomId)
    }
  }

  /// Runs a change, then shows the room and its members as they are now.
  @discardableResult
  private func change(
    _ failure: String, _ action: @escaping () async throws -> Void
  ) async -> Bool {
    errorMessage = nil
    do {
      try await action()
    } catch {
      errorMessage = failure
      return false
    }
    await reloadDetails()
    await reloadMembers()
    return true
  }

  /// Removes a member from the room (Flutter `removeFromGroupChat`), then shows the members as they are now. Returns
  /// whether it worked.
  @discardableResult
  public func remove(_ member: RoomMember) async -> Bool {
    guard member.canBeRemoved else { return false }
    errorMessage = nil
    do {
      try await repository.remove(userId: member.id, roomId: roomId)
      await reloadMembers()
      return true
    } catch {
      errorMessage = localized("Could not remove \(member.name). Please try again.")
      return false
    }
  }

  /// Opens the direct chat with a member (Flutter `openNewChat`); the app closes this room to show it.
  public func message(_ member: RoomMember) async {
    guard let openDirectChat, !member.isOwn else { return }
    errorMessage = nil
    if await !openDirectChat(member.id) {
      errorMessage = localized("Could not open the chat with \(member.name). Please try again.")
    }
  }

  public func call(_ member: RoomMember, isVoice: Bool, with caller: PersonCaller) async {
    guard !member.isOwn else { return }
    errorMessage = nil
    let person = Person(id: member.id, displayName: member.name)
    let task = Task {
      do {
        try await caller.call(person, isVoice: isVoice)
      } catch {
        if !Task.isCancelled {
          errorMessage = localized("Could not start the chat. Please try again.")
        }
      }
    }
    personCall = task
    await task.value
  }

  public func cancelCall() {
    personCall?.cancel()
  }

  /// Whether a member's profile offers Block.
  func canBlock(_ member: RoomMember) -> Bool { blockUser != nil && !member.isOwn }

  /// Blocks a member: nothing from them shows any more, in any room. Returns whether it worked.
  @discardableResult
  public func block(_ member: RoomMember) async -> Bool {
    guard let blockUser, !member.isOwn else { return false }
    errorMessage = nil
    guard await blockUser(member.id) else {
      errorMessage = localized("Could not block \(member.name). Please try again.")
      return false
    }
    return true
  }

  var canReportRoom: Bool { repository.reports != nil && roomReportSupport == .supported }

  func canReport(_ member: RoomMember) -> Bool {
    repository.reports != nil && !member.isOwn && personReportSupport != .unsupported
  }

  func loadReportSupport() async {
    guard let reports = repository.reports else { return }
    roomReportSupport = await reports.roomReportSupport()
    personReportSupport = await reports.personReportSupport()
  }

  func roomReport() async -> ReportFlow? {
    guard let reports = repository.reports, canReportRoom, let check = beginLeaveCheck() else {
      return nil
    }
    let target = ReportTarget.room(roomId)
    let remaining = await reports.remainingSteps(of: target)
    guard let warning = await checkLeave(check) else { return nil }
    let leaveStep = ReportStep(.leave) { [weak self] in await self?.leave() ?? false }
    return ReportFlow(
      title: localized("Report chat"),
      choices: [ReportChoice(localized("Leave this chat"), isOn: true, step: leaveStep)],
      resuming: remaining.contains(.leave) ? [.leave] : [],
      leaveNotes: warning.lines,
      keep: { await reports.keepRemaining($0.isEmpty ? [] : [.leave], of: target) },
      send: { [weak self, roomId] reason in
        do throws(ReportError) {
          try await reports.reportRoom(roomId: roomId, reason: reason)
          return .sent
        } catch {
          guard error == .unsupported else { return .failed }
          self?.roomReportSupport = .unsupported
          return .unsupported
        }
      })
  }

  func personReport(_ member: RoomMember) -> ReportFlow? {
    guard let reports = repository.reports, canReport(member) else { return nil }
    return ReportFlow(title: localized("Report person")) { [weak self] reason in
      do throws(ReportError) {
        try await reports.reportPerson(userId: member.id, reason: reason)
        return .sent
      } catch {
        guard error == .unsupported else { return .failed }
        self?.personReportSupport = .unsupported
        return .unsupported
      }
    }
  }

  public func askToLeave() async {
    guard !isLeaving, let check = beginLeaveCheck() else { return }
    leaveWarning = await checkLeave(check)
  }

  public func cancelLeaveCheck() {
    leaveCheck += 1
    isCheckingLeave = false
  }

  private func beginLeaveCheck() -> Int? {
    guard !isCheckingLeave else { return nil }
    isCheckingLeave = true
    leaveCheck += 1
    return leaveCheck
  }

  private func checkLeave(_ check: Int) async -> LeaveWarning? {
    var name = ""
    if case .loaded(let details) = state { name = details.name }
    let warning = await LeaveCheck.warning(
      for: [LeaveCandidate(id: roomId, name: name)], in: repository)
    guard check == leaveCheck else { return nil }
    isCheckingLeave = false
    return warning
  }

  var canChooseOwner: Bool { members.contains { !$0.assignableRoles.isEmpty } }

  @discardableResult
  public func leave() async -> Bool {
    guard !isLeaving else { return false }
    isLeaving = true
    defer { isLeaving = false }
    errorMessage = nil
    do {
      try await repository.leave(roomId: roomId)
      await repository.reports?.dropKeptSteps(roomId: roomId)
      onLeft()
      return true
    } catch {
      errorMessage = localized("Could not leave the chat. Please try again.")
      return false
    }
  }
}

/// One details page is one value: the room screen pushes it with `navigationDestination(item:)`.
extension RoomDetailsViewModel: Hashable {
  nonisolated public static func == (lhs: RoomDetailsViewModel, rhs: RoomDetailsViewModel) -> Bool {
    lhs === rhs
  }
  nonisolated public func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

/// Shows the app's people picker for one room; the closure runs once people were invited.
public struct InvitePeople {
  public let view:
    @MainActor (_ roomId: String, _ onInvited: @escaping @MainActor () -> Void) -> AnyView

  public init(
    _ view:
      @escaping @MainActor (_ roomId: String, _ onInvited: @escaping @MainActor () -> Void) ->
      AnyView
  ) {
    self.view = view
  }
}
