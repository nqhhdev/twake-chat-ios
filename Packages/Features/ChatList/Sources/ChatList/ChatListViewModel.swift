import DesignSystem
import Domain
import Foundation
import Observation
import SwiftUI

public struct LeaveRequest: Sendable, Equatable {
  public let rooms: [RoomSummary]
  public let warning: LeaveWarning

  var title: String {
    if rooms.count == 1, let room = rooms.first { return localized("Leave \(room.name)?") }
    return localized("Leave \(rooms.count) chats?")
  }
}

/// The chat list: the joined rooms, as the repository orders them (most recent activity first), kept up to date, and
/// the Log out action. Logging out is the app's job: the coordinator passes it in, so this feature does not know the
/// authentication feature (ADR 0005).
@MainActor @Observable
public final class ChatListViewModel {
  public enum State: Equatable {
    case loading
    case loaded([RoomSummary])
    /// Signed in, but the room list has no joined room.
    case empty
    /// The room list could not be started.
    case failed(String)
  }

  public private(set) var state: State = .loading {
    didSet {
      guard state != oldValue else { return }
      rebuildSections(refreshFolds: true)
      for listener in stateListeners.values { listener.yield() }
      pageForSelectedFolder()
    }
  }
  public private(set) var typing: [String: [String]] = [:]
  /// The search field's text; it filters the rooms by name.
  public var query = "" {
    didSet {
      guard query != oldValue else { return }
      if searchTerm != oldValue.trimmingCharacters(in: .whitespacesAndNewlines) {
        searchedRooms = []
      }
      rebuildSections(refreshFolds: false)
    }
  }
  /// Which chats the list shows, as the filter chips under the search field choose.
  public var filter = Filter.all {
    didSet { if filter != oldValue { rebuildSections(refreshFolds: false) } }
  }
  /// The chats picked in select mode.
  public var selection = Set<String>()

  public enum Filter: String, CaseIterable, Identifiable, Sendable {
    case all, unread, favourites, people, groups, broadcasts
    public var id: Self { self }
    public var title: String {
      switch self {
      case .all: localized("All")
      case .unread: localized("Unread")
      case .favourites: localized("Favourites")
      case .people: localized("People")
      case .groups: localized("Groups")
      case .broadcasts: localized("Broadcasts")
      }
    }

    func includes(_ room: RoomSummary) -> Bool {
      switch self {
      case .all: true
      case .unread: room.isUnread || room.mentionCount > 0
      case .favourites: room.isFavourite
      case .people: room.isDirect
      case .groups: !room.isDirect
      case .broadcasts: room.isBroadcast
      }
    }
  }
  public private(set) var isLoggingOut = false
  /// Shown when logout failed and the session is still saved on this device.
  public private(set) var logOutErrorMessage: String?

  @ObservationIgnored private let repository: any RoomListRepository
  public var leaveRequest: LeaveRequest?
  public private(set) var leftRoomIds: Set<String> = []
  public private(set) var isCheckingLeave = false
  @ObservationIgnored private var leaveCheck = 0
  @ObservationIgnored private let onRoomGone: @MainActor (String) -> Void
  @ObservationIgnored private var listedRoomIds: Set<String> = []
  @ObservationIgnored private let logOutAction: @MainActor () async -> Bool
  /// Loads room pictures; `nil` shows initials only.
  @ObservationIgnored public let media: (any MediaRepository)?
  /// The invitations being accepted or declined.
  public private(set) var answering: Set<String> = []
  /// Why the last accept or decline failed.
  public private(set) var inviteErrorMessage: String?
  /// Counts `start()` calls, so an earlier call whose stream a later one ended does not stop the later one.
  @ObservationIgnored private var startCount = 0

  /// - Parameter logOut: Signs out and returns `true`, or returns `false` when the session is still saved and the user
  ///   should try again.
  /// The chats the user left; `nil` hides "Archived chats".
  @ObservationIgnored private let archive: (any ArchivedRoomsRepository)?
  /// The homeserver's public groups; `nil` hides "Public groups".
  @ObservationIgnored private let publicRooms: (any PublicRoomsRepository)?
  /// What spaces hold; `nil` opens a space as a plain room.
  @ObservationIgnored private let spaces: (any SpacesRepository)?

  public init(
    repository: any RoomListRepository, media: (any MediaRepository)? = nil,
    archive: (any ArchivedRoomsRepository)? = nil,
    publicRooms: (any PublicRoomsRepository)? = nil,
    spaces: (any SpacesRepository)? = nil,
    messageSearch: (any RoomSearchRepository)? = nil,
    doNotDisturb: DoNotDisturb? = nil,
    saved: (any SavedMessagesRepository)? = nil,
    threadPrefs: (any ThreadPrefsRepository)? = nil,
    activityReactions: (any ActivityReactionsRepository)? = nil,
    people: (any PeopleRepository)? = nil,
    reports: (any ReportRepository)? = nil,
    block: (@Sendable (String) async -> Bool)? = nil,
    openPerson: (@MainActor (String) async -> Bool)? = nil,
    previewTimeline: (@MainActor (String) -> any TimelineRepository)? = nil,
    presence: (@Sendable (String) async -> Presence?)? = nil,
    folders: (any FoldersRepository)? = nil,
    calls: (any RoomCallRepository)? = nil,
    activityClock: any Clock<Duration> = ContinuousClock(),
    onRoomGone: @escaping @MainActor (String) -> Void = { _ in },
    logOut: @escaping @MainActor () async -> Bool
  ) {
    self.onRoomGone = onRoomGone
    self.foldersRepository = folders
    self.calls = calls
    self.presence = presence
    self.previewTimeline = previewTimeline
    self.people = people
    self.reports = reports
    self.blockPerson = block
    self.openPerson = openPerson
    self.saved = saved
    self.threadPrefs = threadPrefs
    activity = ActivityStore(
      reactions: activityReactions, threads: threadPrefs, clock: activityClock)
    self.doNotDisturb = doNotDisturb
    self.messageSearch = messageSearch
    self.spaces = spaces
    self.archive = archive
    self.publicRooms = publicRooms
    self.repository = repository
    self.media = media
    self.logOutAction = logOut
  }

  @ObservationIgnored private let calls: (any RoomCallRepository)?
  private(set) var callsAvailable = false
  @ObservationIgnored private var isCheckingCalls = false
  public var isInCall: @MainActor (String) -> Bool = { _ in false }
  @ObservationIgnored private let messageSearch: (any RoomSearchRepository)?
  @ObservationIgnored let saved: (any SavedMessagesRepository)?
  @ObservationIgnored let threadPrefs: (any ThreadPrefsRepository)?
  @ObservationIgnored let activity: ActivityStore
  @ObservationIgnored private let people: (any PeopleRepository)?
  @ObservationIgnored private let reports: (any ReportRepository)?
  @ObservationIgnored private let blockPerson: (@Sendable (String) async -> Bool)?
  public private(set) var canReportRooms = false
  public var inviteReport: ReportFlow?
  @ObservationIgnored private let openPerson: (@MainActor (String) async -> Bool)?
  /// The people the search text finds (the user directory and ToM contacts), for the global search.
  public private(set) var peopleResults: [Person] = []
  @ObservationIgnored let presence: (@Sendable (String) async -> Presence?)?
  @ObservationIgnored let foldersRepository: (any FoldersRepository)?
  public internal(set) var folderState = FolderState() {
    didSet { if folderState != oldValue { rebuildSections(refreshFolds: false) } }
  }
  public internal(set) var selectedFolderId: String? {
    didSet {
      guard selectedFolderId != oldValue else { return }
      rebuildSections(refreshFolds: false)
      pageForSelectedFolder()
    }
  }
  var sections = ChatListSections()
  @ObservationIgnored private var roomIndex = ChatListSections.RoomIndex()
  @ObservationIgnored private var sectionIdentity: [String] = []
  @ObservationIgnored private var typingRange = TypingRange()
  @ObservationIgnored private var followedTyping: Set<String> = []
  @ObservationIgnored private var typingReport: Task<Void, Never>?
  private(set) var sectionBuilds = 0
  public private(set) var sectionsVersion = 0
  var presenceDots: [String: Presence.Dot] = [:]
  @ObservationIgnored var presenceFetchedAt: [String: ContinuousClock.Instant] = [:]

  /// Opens the direct chat with someone the search found, creating it when needed.
  public func open(_ person: Person) async {
    guard let openPerson else { return }
    if await !openPerson(person.id) { actionErrorMessage = localized("Could not open the chat.") }
  }

  /// Reading and turning off the account's do not disturb, given by the app from the account settings.
  public struct DoNotDisturb: Sendable {
    public let isOn: @Sendable () async -> Bool
    public let turnOff: @Sendable () async -> Bool

    public init(
      isOn: @escaping @Sendable () async -> Bool, turnOff: @escaping @Sendable () async -> Bool
    ) {
      self.isOn = isOn
      self.turnOff = turnOff
    }
  }
  @ObservationIgnored private let doNotDisturb: DoNotDisturb?
  /// Do not disturb is on: the list shows a banner to turn it off.
  public private(set) var isDoNotDisturbOn = false

  public func refreshDoNotDisturb() async {
    guard let doNotDisturb else { return }
    let on = await doNotDisturb.isOn()
    guard on != isDoNotDisturbOn else { return }
    withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { isDoNotDisturbOn = on }
  }

  public func turnOffDoNotDisturb() async {
    guard let doNotDisturb else { return }
    if await doNotDisturb.turnOff() {
      withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { isDoNotDisturbOn = false }
    } else {
      actionErrorMessage = localized("Could not turn off Do Not Disturb.")
    }
  }
  /// The messages the server found for the search text, in rooms the list knows.
  public private(set) var messageResults: [RoomSearchResult] = []
  public private(set) var isSearchingMessages = false
  @ObservationIgnored private var searchedRooms: [RoomSummary] = [] {
    didSet { if searchedRooms != oldValue { rebuildSections(refreshFolds: false) } }
  }
  @ObservationIgnored private var unloadedUnread: [RoomSummary] = [] {
    didSet { if unloadedUnread != oldValue { rebuildSections(refreshFolds: true) } }
  }
  @ObservationIgnored private var unloadedFavourites: [RoomSummary] = [] {
    didSet { if unloadedFavourites != oldValue { rebuildSections(refreshFolds: false) } }
  }
  @ObservationIgnored private var resolvedRooms: [String: RoomSummary] = [:]
  @ObservationIgnored private var stateListeners: [UUID: AsyncStream<Void>.Continuation] = [:]
  @ObservationIgnored private var pagedRoomCount = 0
  @ObservationIgnored private(set) var folderPaging: Task<Void, Never>?

  private static let olderRoomsDebounce = Duration.milliseconds(300)
  private static let goneRoomWait = Duration.seconds(2)

  private var searchTerm: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

  private var mayHaveOlderRooms: Bool { loadedRooms.count >= RoomListPage.size }

  public func searchOlderRooms(clock: some Clock<Duration> = ContinuousClock()) async {
    let term = searchTerm
    guard let older = await olderRooms(named: term, clock: clock) else { return }
    for await found in older {
      guard !Task.isCancelled, term == searchTerm else { return }
      searchedRooms = found
    }
  }

  public func olderRooms(
    named query: String, clock: some Clock<Duration> = ContinuousClock()
  ) async -> AsyncStream<[RoomSummary]>? {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !term.isEmpty, mayHaveOlderRooms else { return nil }
    guard (try? await clock.sleep(for: Self.olderRoomsDebounce)) != nil else { return nil }
    return await repository.rooms(matching: .named(term))
  }

  public var followsOlderRooms: Bool { mayHaveOlderRooms }

  public func followOlderUnread() async {
    guard followsOlderRooms else {
      unloadedUnread = []
      return
    }
    for await found in await repository.rooms(matching: .unread) {
      guard !Task.isCancelled else { return }
      unloadedUnread = found
    }
  }

  public func followOlderFavourites() async {
    guard followsOlderRooms else {
      unloadedFavourites = []
      return
    }
    for await found in await repository.rooms(matching: .favourites) {
      guard !Task.isCancelled else { return }
      unloadedFavourites = found
    }
  }

  private func pageForSelectedFolder() {
    guard selectedFolderId != nil, mayHaveOlderRooms, loadedRooms.count != pagedRoomCount else {
      return
    }
    pagedRoomCount = loadedRooms.count
    folderPaging = Task { await loadMore() }
  }

  /// Searches the server's messages for the search text, after a short pause in typing (the caller's task is
  /// cancelled by the next keystroke). Encrypted messages are not on the server's index.
  public func searchMessages(clock: some Clock<Duration> = ContinuousClock()) async {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard term.count >= 2 else {
      messageResults = []
      resolvedRooms = [:]
      peopleResults = []
      return
    }
    guard let messageSearch else {
      try? await clock.sleep(for: .milliseconds(400))
      guard !Task.isCancelled else { return }
      let persons = await searchPeople(term)
      guard !Task.isCancelled else { return }
      withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { peopleResults = persons }
      return
    }
    try? await clock.sleep(for: .milliseconds(400))
    guard !Task.isCancelled else { return }
    isSearchingMessages = true
    defer { isSearchingMessages = false }
    async let found = searchPeople(term)
    let page = try? await messageSearch.searchEverywhere(term, from: nil)
    let persons = await found
    guard !Task.isCancelled, term == query.trimmingCharacters(in: .whitespacesAndNewlines) else {
      return
    }
    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { peopleResults = persons }
    let results = page?.results ?? []
    var known = Set(allJoinedRooms.map(\.id))
    let older = await olderRooms(of: results, known: known)
    guard !Task.isCancelled, term == searchTerm else { return }
    resolvedRooms = older
    known.formUnion(older.keys)
    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
      messageResults = results.filter { $0.roomId.map(known.contains) ?? false }
    }
  }

  private func olderRooms(of results: [RoomSearchResult], known: Set<String>) async -> [String:
    RoomSummary]
  {
    guard mayHaveOlderRooms else { return [:] }
    var older: [String: RoomSummary] = [:]
    for roomId in Set(results.compactMap(\.roomId)).subtracting(known) {
      guard let room = await repository.summary(roomId: roomId), !room.isInvite else { continue }
      older[roomId] = room
    }
    return older
  }

  /// At most five people, leaving out those already shown as a direct chat in the list.
  private func searchPeople(_ term: String) async -> [Person] {
    guard let people, let found = try? await people.search(term) else { return [] }
    let shown = Set(visibleRooms.filter(\.isDirect).map(\.name))
    return Array(found.filter { !shown.contains($0.name) }.prefix(5))
  }

  /// Every loaded room the user is in, whatever the search text and filter: what the app icon badge counts.
  public var allJoinedRooms: [RoomSummary] { sections.allJoinedRooms }

  public var knownUnread: Int? {
    switch state {
    case .loading, .failed: nil
    case .loaded, .empty: RoomSummary.appBadge(for: allJoinedRooms)
    }
  }

  /// The room a message result belongs to.
  public func room(of result: RoomSearchResult) -> RoomSummary? {
    guard let roomId = result.roomId else { return nil }
    return sections.roomsById[roomId] ?? resolvedRooms[roomId]
  }

  public var hasSpaces: Bool { spaces != nil }

  /// Whether the list offers "Archived chats".
  public var hasArchive: Bool { archive != nil }

  /// The page of a space; a room picked there opens through `onOpen`. `nil` when the app gave no spaces.
  public func makeSpace(
    _ space: RoomSummary, onOpen: @escaping @MainActor (RoomSummary) -> Void
  ) -> SpaceViewModel? {
    guard let spaces, space.isSpace else { return nil }
    return SpaceViewModel(
      space: space, repository: spaces,
      picture: { @Sendable [weak self] reference in await self?.picture(reference) },
      onOpen: onOpen,
      markRead: { [repository] roomId in try? await repository.setUnread(false, roomId: roomId) })
  }

  public func makeNewSpace(onCreated: @escaping @MainActor (RoomSummary) -> Void)
    -> NewSpaceViewModel?
  {
    spaces.map { NewSpaceViewModel(repository: $0, onCreated: onCreated) }
  }

  /// The timeline of a room by its id, for the long-press preview; `nil` shows the menu without a preview.
  @ObservationIgnored private let previewTimeline: (@MainActor (String) -> any TimelineRepository)?

  /// Whether a long press on `room` shows its latest messages above the menu. Spaces and invitations keep the plain menu.
  public func hasPreview(_ room: RoomSummary) -> Bool {
    previewTimeline != nil && !room.isSpace && !room.isInvite
  }

  /// The preview's model on a new timeline of `room`, or `nil` when `hasPreview(room)` is false.
  public func makePreview(_ room: RoomSummary) -> ChatPreviewViewModel? {
    guard hasPreview(room), let previewTimeline else { return nil }
    return ChatPreviewViewModel(room: room, repository: previewTimeline(room.id))
  }

  /// The public groups screen's model; joining a group opens it through `onJoined`.
  public func makePublicRooms(
    onJoined: @escaping @MainActor (RoomSummary) -> Void
  ) -> PublicRoomsViewModel? {
    publicRooms.map { PublicRoomsViewModel(repository: $0, onJoined: onJoined) }
  }

  /// The archive screen's model.
  public func makeArchive() -> ArchivedChatsViewModel? {
    archive.map(ArchivedChatsViewModel.init(repository:))
  }

  public func refreshReportSupport() async {
    guard let reports else { return }
    canReportRooms = await reports.roomReportSupport() == .supported
  }

  public func openReport(of invite: RoomSummary) async {
    guard let reports, canReportRooms else { return }
    let inviter = await reports.inviter(roomId: invite.id)
    let target = ReportTarget.invitation(invite.id)
    let remaining = await reports.remainingSteps(of: target)
    guard inviteReport == nil else { return }
    let decline = ReportStep(.decline) { [weak self] in
      await self?.answerInvite(invite, accept: false) ?? false
    }
    var choices: [ReportChoice] = []
    if let inviter, let blockPerson {
      let block = ReportStep(.block) { await blockPerson(inviter.id) }
      choices = [ReportChoice(localized("Block \(inviter.name)"), isOn: false, step: block)]
    }
    inviteReport = ReportFlow(
      title: localized("Report invitation"), steps: [decline], choices: choices,
      resuming: remaining.map(\.stepKind),
      keep: { await reports.keepRemaining($0.map(\.followUp), of: target) },
      send: { [weak self] reason in
        do throws(ReportError) {
          try await reports.reportRoom(roomId: invite.id, reason: reason)
          return .sent
        } catch {
          guard error == .unsupported else { return .failed }
          self?.canReportRooms = false
          return .unsupported
        }
      })
  }

  /// Joins the invited room (`accept`) or refuses it; the room list then shows the room joined, or drops it.
  @discardableResult
  public func answerInvite(_ room: RoomSummary, accept: Bool) async -> Bool {
    guard !answering.contains(room.id) else { return false }
    answering.insert(room.id)
    defer { answering.remove(room.id) }
    inviteErrorMessage = nil
    do {
      if accept {
        try await repository.accept(roomId: room.id)
      } else {
        try await repository.decline(roomId: room.id)
      }
    } catch {
      inviteErrorMessage =
        accept
        ? localized("Could not join the room.") : localized("Could not decline the invitation.")
      return false
    }
    await reports?.dropKeptSteps(roomId: room.id)
    return true
  }

  func dropGoneReports() async {
    guard let reports else { return }
    for target in await reports.keptTargets() {
      let roomId: String
      let kept: RoomStay
      switch target {
      case .room(let id): (roomId, kept) = (id, .joined)
      case .invitation(let id): (roomId, kept) = (id, .invited)
      case .person: continue
      }
      if let now = await repository.stay(roomId: roomId), now != kept {
        await reports.keepRemaining([], of: target)
      }
    }
  }

  @ObservationIgnored public var onRooms: (@MainActor ([RoomSummary], [RoomSummary]) -> Void)?

  /// Loads a room's picture as data, for the avatar.
  public var mediaPreviews: (any MediaPreviewRepository)? {
    didSet {
      showsInviteAvatars =
        mediaPreviews.map { $0.lastKnown()?.showsInviteAvatars ?? false } ?? true
    }
  }
  public private(set) var showsInviteAvatars = true
  @ObservationIgnored public var dataSaver: DataSaver?
  private(set) var pausesPresence = false

  func followNetwork() async {
    guard let dataSaver else { return }
    for await policy in dataSaver.changes() where policy.pollsPresence == pausesPresence {
      pausesPresence = !policy.pollsPresence
      presenceDots = [:]
      presenceFetchedAt = [:]
    }
  }

  func avatar(of room: RoomSummary) -> MediaReference? {
    room.isInvite && !showsInviteAvatars ? nil : room.avatar
  }

  private func followMediaPreviews() async {
    guard let mediaPreviews else { return }
    for await config in await mediaPreviews.changes() {
      showsInviteAvatars = config.showsInviteAvatars
    }
  }

  public func picture(_ reference: MediaReference) async -> Data? {
    try? await media?.thumbnail(reference, width: 112, height: 112)
  }

  /// Starts the room list and follows its updates until the calling task is cancelled (the screen goes away) or the
  /// repository stops; the room list is then stopped, unless a later `start()` has begun meanwhile: starting again ends
  /// the earlier stream, and stopping then would end the later one too.
  public func start() async {
    startCount += 1
    pagedRoomCount = 0
    let thisStart = startCount
    state = .loading
    typing = [:]
    let rooms: AsyncStream<[RoomSummary]>
    do {
      rooms = try await repository.start()
    } catch {
      if thisStart == startCount { state = .failed(localized("Could not load your rooms.")) }
      return
    }
    let previews = Task { [weak self] in
      await self?.followMediaPreviews()
    }
    defer { previews.cancel() }
    let network = Task { [weak self] in
      await self?.followNetwork()
    }
    defer { network.cancel() }
    let typingUpdates = Task { [weak self, repository] in
      for await names in await repository.typing() {
        guard let self, self.startCount == thisStart else { return }
        self.typing = names
      }
    }
    defer { typingUpdates.cancel() }
    checkCallAvailability()
    for await list in rooms where thisStart == startCount {
      state = list.isEmpty ? .empty : .loaded(list)
      onRooms?(allJoinedRooms, unloadedFavourites)
      if list.contains(where: \.hasActiveCall) { checkCallAvailability() }
      await dropGoneReports()
      await reportGoneRooms(list)
    }
    if thisStart == startCount { await repository.stop() }
  }

  private func reportGoneRooms(_ list: [RoomSummary]) async {
    let listed = Set(list.filter { !$0.isInvite }.map(\.id))
    let missing = listedRoomIds.subtracting(listed)
    listedRoomIds = listed
    for roomId in missing where await repository.stay(roomId: roomId) == .gone {
      onRoomGone(roomId)
    }
  }

  func rowAppeared(_ roomId: String) {
    typingRange.appeared(roomId)
    reportTypingRooms()
  }

  func rowDisappeared(_ roomId: String) {
    typingRange.disappeared(roomId)
    reportTypingRooms()
  }

  func showsOpenRoom(_ roomId: String?) {
    typingRange.openRoomId = roomId
    reportTypingRooms()
  }

  private func reportTypingRooms() {
    guard typingReport == nil else { return }
    typingReport = Task { [weak self] in await self?.sendTypingRooms() }
  }

  private func sendTypingRooms() async {
    defer { typingReport = nil }
    while true {
      let order = (sections.favouriteRooms + sections.otherRooms + sections.lowPriorityRooms)
        .map(\.id)
      let wanted = typingRange.rooms(in: order)
      guard wanted != followedTyping else { return }
      followedTyping = wanted
      await repository.followTyping(in: wanted)
    }
  }

  private func checkCallAvailability() {
    guard let calls, !callsAvailable, !isCheckingCalls else { return }
    isCheckingCalls = true
    Task { [weak self] in
      let available = await calls.passiveAvailability() == .available
      self?.callsAvailable = available
      self?.isCheckingCalls = false
    }
  }

  func showsCall(in room: RoomSummary) -> Bool {
    guard callsAvailable, !room.isInvite, !room.isArchived, !room.isSpace else { return false }
    return RoomCallState.isLive(hasRoomCall: room.hasActiveCall, isOwnCall: isInCall(room.id))
  }

  public func logOut() async {
    guard !isLoggingOut else { return }
    isLoggingOut = true
    defer { isLoggingOut = false }
    logOutErrorMessage = nil
    if await !logOutAction() {
      logOutErrorMessage = localized("Could not log out. Please try again.")
    }
  }

  /// The loaded rooms whose name contains the search text, all of them when it is empty.
  public var visibleRooms: [RoomSummary] { sections.visibleRooms }

  /// The invitations among the visible rooms; the list groups them in their own section.
  public var invites: [RoomSummary] { sections.invites }

  /// The joined rooms among the visible rooms.
  public var joinedRooms: [RoomSummary] { sections.joinedRooms }

  /// The joined favourites, shown first.
  public var favouriteRooms: [RoomSummary] { sections.favouriteRooms }

  /// The joined rooms that are neither favourites nor low priority.
  public var otherRooms: [RoomSummary] { sections.otherRooms }

  /// The joined rooms put in low priority, shown last (a favourite stays with the favourites).
  public var lowPriorityRooms: [RoomSummary] { sections.lowPriorityRooms }

  private func rebuildSections(refreshFolds: Bool) {
    sectionBuilds += 1
    if refreshFolds {
      roomIndex = ChatListSections.RoomIndex.make(state: state, unloadedUnread: unloadedUnread)
    }
    var rooms = roomIndex.rooms
    var foldedNames = roomIndex.foldedNames
    var older: [RoomSummary] = []
    var extra = searchTerm.isEmpty ? [] : searchedRooms
    if filter == .unread { extra += unloadedUnread }
    extra += unloadedFavourites
    if !extra.isEmpty {
      var seen = Set(rooms.map(\.id))
      older = extra.filter { seen.insert($0.id).inserted }
      rooms += older
      foldedNames += older.map { ChatListSections.FoldedName(name: $0.name) }
    }
    var built = ChatListSections.partition(
      rooms: rooms, foldedNames: foldedNames, query: query
    ) { room in
      filter.includes(room) && isInSelectedFolder(room)
    }
    built.allJoinedRooms = roomIndex.allJoinedRooms
    built.roomsById = roomIndex.roomsById
    for room in older where !room.isInvite { built.roomsById[room.id] = room }
    built.spaceUnreadById = roomIndex.spaceUnreadById
    built.inbox = roomIndex.inbox
    built.mentioned = roomIndex.mentioned
    built.hasActivity = !roomIndex.inbox.isEmpty
    built.mentionTotal = roomIndex.mentionTotal
    let identity = built.identity
    if identity != sectionIdentity {
      sectionIdentity = identity
      sectionsVersion += 1
    }
    sections = built
    reportTypingRooms()
  }

  /// Puts a room in low priority, or takes it out.
  public func setLowPriority(_ lowPriority: Bool, room: RoomSummary) async {
    await act(localized("Could not update the chat.")) {
      [repository] () async throws(RoomListError) in
      try await repository.setLowPriority(lowPriority, roomId: room.id)
    }
  }

  /// Why the last swipe action failed.
  public internal(set) var actionErrorMessage: String?

  /// Marks a room as unread, or as read.
  public func setUnread(_ unread: Bool, room: RoomSummary) async {
    await act(localized("Could not update the chat.")) {
      [repository] () async throws(RoomListError) in
      try await repository.setUnread(unread, roomId: room.id)
    }
  }

  /// Adds a room to the favourites, or takes it out.
  public func setFavourite(_ favourite: Bool, room: RoomSummary) async {
    await act(localized("Could not update the favourites.")) {
      [repository] () async throws(RoomListError) in
      try await repository.setFavourite(favourite, roomId: room.id)
    }
  }

  /// Mutes a room, or goes back to the default notifications.
  public func setMuted(_ muted: Bool, room: RoomSummary) async {
    await act(localized("Could not change the notifications.")) {
      [repository] () async throws(RoomListError) in
      try await repository.setMuted(muted, roomId: room.id)
    }
  }

  /// The picked chats.
  public var selectedRooms: [RoomSummary] { joinedRooms.filter { selection.contains($0.id) } }

  /// Marks every picked chat read, then ends select mode.
  public func markSelectionRead() async {
    for room in selectedRooms { await setUnread(false, room: room) }
    selection = []
  }

  /// Mutes every picked chat, or unmutes them all when all are muted already.
  public func toggleSelectionMuted() async {
    let rooms = selectedRooms
    let mute = !rooms.allSatisfy(\.isMuted)
    for room in rooms { await setMuted(mute, room: room) }
    selection = []
  }

  /// Adds every picked chat to the favourites, or takes them out when all are favourites already.
  public func toggleSelectionFavourite() async {
    let rooms = selectedRooms
    let favourite = !rooms.allSatisfy(\.isFavourite)
    for room in rooms { await setFavourite(favourite, room: room) }
    selection = []
  }

  public func askToLeave(_ rooms: [RoomSummary]) async {
    guard !isCheckingLeave, !rooms.isEmpty else { return }
    isCheckingLeave = true
    leaveCheck += 1
    let check = leaveCheck
    leftRoomIds.subtract(rooms.map(\.id))
    let warning = await LeaveCheck.warning(
      for: rooms.map { LeaveCandidate(id: $0.id, name: $0.name) }, in: repository)
    guard check == leaveCheck else { return }
    isCheckingLeave = false
    leaveRequest = LeaveRequest(rooms: rooms, warning: warning)
  }

  public func cancelLeaveCheck() {
    leaveCheck += 1
    isCheckingLeave = false
  }

  public func askToLeaveSelection() async {
    await askToLeave(selectedRooms)
  }

  public func confirmLeave(_ request: LeaveRequest) async {
    leaveRequest = nil
    for room in request.rooms { await leave(room) }
    selection = []
  }

  /// Leaves a room.
  public func leave(_ room: RoomSummary) async {
    await act(localized("Could not leave the chat.")) {
      [self, repository, reports] () async throws(RoomListError) in
      try await repository.leave(roomId: room.id)
      self.leftRoomIds.insert(room.id)
      self.onRoomGone(room.id)
      await reports?.dropKeptSteps(roomId: room.id)
    }
  }

  private func act(
    _ failure: String, _ action: () async throws(RoomListError) -> Void
  ) async {
    actionErrorMessage = nil
    do { try await action() } catch { actionErrorMessage = failure }
  }

  public var showsNoResults: Bool {
    visibleRooms.isEmpty && peopleResults.isEmpty && messageResults.isEmpty
      && !isSearchingMessages
  }

  public func loadMore() async {
    await repository.loadMore()
  }

  public func retryUndecryptedPreviews() async {
    let undecrypted = loadedRooms.filter { $0.lastMessageKind == .encrypted }.map(\.id)
    guard !undecrypted.isEmpty else { return }
    await repository.retryDecryption(roomIds: undecrypted)
  }

  /// Every loaded room, ignoring the list's search and filter, so a notification can find its room.
  public var loadedRooms: [RoomSummary] {
    switch state {
    case .loaded(let rooms): rooms
    default: []
    }
  }

  public func summary(
    for roomId: String, waitingUpTo limit: Duration = .seconds(10),
    clock: some Clock<Duration> = ContinuousClock()
  ) async -> RoomSummary? {
    let (changes, continuation) = AsyncStream<Void>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    let id = UUID()
    stateListeners[id] = continuation
    defer { stateListeners[id] = nil }
    if let found = await knownSummary(roomId) { return found }
    let isGone = await repository.stay(roomId: roomId) == .gone
    let wait = isGone ? min(limit, Self.goneRoomWait) : limit
    let found = try? await withTimeout(wait, clock: clock) { [weak self] () -> RoomSummary? in
      for await _ in changes {
        if let found = await self?.knownSummary(roomId) { return found }
      }
      return nil
    }
    if Task.isCancelled { return nil }
    if let found = found ?? nil { return found }
    return await knownSummary(roomId)
  }

  private func knownSummary(_ roomId: String) async -> RoomSummary? {
    if let found = loadedRooms.first(where: { $0.id == roomId }) { return found }
    return await repository.summary(roomId: roomId)
  }

  /// The row's preview: "sender: text", or the text alone when the sender is unknown; `nil` without a text message.
  public static func preview(of room: RoomSummary) -> String? {
    guard let body = body(of: room) else { return nil }
    // An emote reads as a sentence: "Alice waves" (web `roomRowText.ts`).
    if room.lastMessageKind == .emote {
      let name = room.isLastMessageOwn ? localized("You") : room.lastMessageSender
      return name.map { "\($0) \(body)" } ?? body
    }
    // "You:" on the user's own message; no name in a direct chat, where only one person writes to the user.
    if room.isLastMessageOwn { return localized("You: \(body)") }
    guard !room.isDirect, let sender = room.lastMessageSender else { return body }
    return "\(sender): \(body)"
  }

  /// Who types in the room, in place of its last message: "typing…" in a direct chat, where only one person can, and
  /// the names in a group.
  public func typingLine(of room: RoomSummary) -> String? {
    guard let names = typing[room.id], !names.isEmpty else { return nil }
    return room.isDirect ? localized("typing…") : TypingText.line(for: names)
  }

  /// The last message as the row names it: its text, or what it is when it has none to show (a picture without a
  /// caption, a voice message, a poll, a deleted or undecryptable message), as the Flutter and web chat lists do.
  static func body(of room: RoomSummary) -> String? {
    let text = room.lastMessageText
    return switch room.lastMessageKind {
    case nil, .text, .emote, .notice: text
    case .picture: text ?? localized("Photo")
    case .video: text ?? localized("Video")
    case .audio: localized("Audio")
    case .voice: localized("Voice message")
    case .file: text ?? localized("File")
    case .location: localized("Location")
    case .sticker: localized("Sticker")
    case .poll: text.map { localized("Poll: \($0)") } ?? localized("Poll")
    case .deleted: localized("Message deleted")
    case .encrypted: localized("Encrypted message")
    case .call, .voiceCall, .videoCall: callText(of: room)
    }
  }

  private static func callText(of room: RoomSummary) -> String {
    if room.hasActiveCall { return localized("Call in progress") }
    return switch room.lastMessageKind {
    case .voiceCall: localized("Voice call")
    case .videoCall: localized("Video call")
    default: localized("Call")
    }
  }

  /// The time beside a room, as the Flutter chat list writes it (`localizedTimeShort`): the hour today, the weekday
  /// this week, the day and month this year, the full date before.
  public static func timeText(_ date: Date, now: Date = .now, calendar: Calendar = .current)
    -> String
  {
    var style = Date.FormatStyle.dateTime
    style.calendar = calendar
    style.timeZone = calendar.timeZone
    style.locale = calendar.locale ?? .autoupdatingCurrent
    if calendar.isDate(date, inSameDayAs: now) { return date.formatted(style.hour().minute()) }
    if let days = calendar.dateComponents([.day], from: date, to: now).day, days < 7 {
      return date.formatted(style.weekday(.abbreviated))
    }
    if calendar.isDate(date, equalTo: now, toGranularity: .year) {
      return date.formatted(style.day().month(.abbreviated))
    }
    return date.formatted(style.day().month(.twoDigits).year(.twoDigits))
  }
}

extension ReportFollowUp {
  fileprivate var stepKind: ReportStepKind {
    switch self {
    case .leave: .leave
    case .decline: .decline
    case .block: .block
    }
  }
}

extension ReportStepKind {
  fileprivate var followUp: ReportFollowUp {
    switch self {
    case .leave: .leave
    case .decline: .decline
    case .block: .block
    }
  }
}
