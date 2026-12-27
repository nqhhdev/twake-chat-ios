import DesignSystem
import Domain
import Foundation
import Observation
import SwiftUI
import UIKit

/// One room: its timeline, kept up to date, and the composer, as the Flutter app's `lib/pages/chat` shows them. The
/// composer sends Markdown text, replies to a message or edits one of the user's own; a message's menu reacts, copies or
/// deletes it. Message content is never logged.
@MainActor @Observable
public final class RoomViewModel {
  public enum State: Equatable {
    case loading
    case loaded([TimelineItem])
    case failed(String)
  }

  /// What the composer is doing besides sending a new message.
  public enum ComposerMode: Equatable {
    case new
    case reply(eventId: String, to: TimelineMessage.Reply)
    case edit(eventId: String, isEmote: Bool = false)
    case editCaption(eventId: String, message: TimelineMessage)

    var isEdit: Bool {
      switch self {
      case .new, .reply: false
      case .edit, .editCaption: true
      }
    }
  }

  public let roomId: String
  public private(set) var roomName: String
  /// The root of the thread this screen shows, or `nil` for the room's main timeline.
  public let threadRootId: String?
  /// The thread pushed from this room, while it shows.
  public var openedThread: RoomViewModel? {
    didSet { if oldValue !== openedThread { oldValue?.closeThread() } }
  }
  @ObservationIgnored private let threadTimeline: ThreadTimeline?
  /// The room's picture, or `nil` when it has none.
  public private(set) var roomAvatar: MediaReference?
  public internal(set) var state: State = .loading {
    didSet { rebuildRows() }
  }
  public var rows: [ChatRow] {
    if display() != appliedRows?.settings { rebuildRows() }
    _ = state
    _ = gifsOff
    return rowCache
  }
  @ObservationIgnored private var rowCache: [ChatRow] = []
  @ObservationIgnored var rowSnapshot: TimelineRows.Snapshot?
  @ObservationIgnored var reusesUnchangedRows = true
  @ObservationIgnored private var appliedRows: RowsInput?
  @ObservationIgnored var rowsGeneration = 0
  @ObservationIgnored var makeRows: @MainActor ([TimelineItem], Bool) -> [ChatRow] = {
    items, gifsOff in
    TimelineRows.rows(from: items, gifsOff: gifsOff)
  }
  public var isFollowingLive = true {
    didSet { updateMarkReadScheduling(wasEligible: oldValue && isSceneActive) }
  }
  public var isSceneActive = true {
    didSet { updateMarkReadScheduling(wasEligible: isFollowingLive && oldValue) }
  }
  public var markReadDelay: Duration = .seconds(1)
  @ObservationIgnored var waitForMarkRead: (Duration) async -> Void = { delay in
    try? await Task.sleep(for: delay)
  }
  @ObservationIgnored private var markReadTask: Task<Void, Never>?
  @ObservationIgnored private var rowsWaiters: [UUID: AsyncStream<Void>.Continuation] = [:]
  @ObservationIgnored var rowsClock: any Clock<Duration> = ContinuousClock()
  public internal(set) var typedEdits = 0
  public var draft = "" {
    didSet { updateMentionSuggestions() }
  }
  public internal(set) var offeredDraft: String?
  public internal(set) var partCount = 1
  @ObservationIgnored var sendingParts = 0
  @ObservationIgnored var uploadSpan: ClosedRange<Double> = 0...1
  @ObservationIgnored var isPreparingText = false
  @ObservationIgnored var heldDraft = ""
  @ObservationIgnored var heldMentions: [RoomMember] = []
  public var isConfirmingCaptionRemoval = false
  /// The people picked from the @ suggestions, by the name the draft shows; sending turns each into a mention.
  public internal(set) var mentions: [RoomMember] = []
  /// The room's members, loaded the first time the user types "@".
  public internal(set) var members: [RoomMember] = [] {
    didSet {
      guard members != oldValue else { return }
      memberDirectory = nil
      updateMentionSuggestions()
    }
  }
  public internal(set) var mentionSuggestions: [RoomMember] = []
  @ObservationIgnored var memberDirectory: MemberDirectory?
  @ObservationIgnored var hasAllMembers = false
  @ObservationIgnored var reloadClock: any Clock<Duration> = ContinuousClock()
  @ObservationIgnored var memberLoads = LoadOrder()
  @ObservationIgnored var didLoadMembers = false
  public internal(set) var composerMode: ComposerMode = .new
  public internal(set) var isLoadingOlder = false
  var readerTouched = false
  public internal(set) var reachedStart = false
  /// How far the timeline loads older pages by itself.
  public var historyLoading = HistoryLoading()
  /// Loading by itself stopped (`HistoryLoading`): the top of the timeline offers "Load earlier messages".
  public internal(set) var isHistoryPaused = false
  /// A list of this timeline held the start of the room; a later list without it means the SDK reset the timeline.
  @ObservationIgnored var sawTimelineStart = false
  public internal(set) var errorMessage: String?
  var decryptRetry = DecryptRetryGate()
  /// The other members typing now, by name.
  public private(set) var typingNames: [String] = []
  /// How many attachments are uploading.
  public internal(set) var uploadCount = 0
  public internal(set) var uploadProgress: Double?
  @ObservationIgnored var currentUpload: UUID?
  public internal(set) var compressionProgress: Double?
  @ObservationIgnored var preparations: [UUID: Task<Void, Never>] = [:]
  @ObservationIgnored var prepareMedia: MediaPreparation = {
    try await MediaPreparer.prepare(
      $0, kind: $1, mimeType: $2, size: $3, quality: $4, in: $5, progress: $6)
  }
  @ObservationIgnored var cancelClock: any Clock<Duration> = ContinuousClock()
  @ObservationIgnored var compressions: [UUID: Double] = [:]
  @ObservationIgnored var shownCompression: UUID?
  @ObservationIgnored var sendsInFlight = 0
  @ObservationIgnored var sendHolds: [@Sendable () -> Void] = []
  @ObservationIgnored var sendWaiters: [CheckedContinuation<Void, Never>] = []
  @ObservationIgnored var isOpeningTimeline = false
  @ObservationIgnored var openWaiters: [CheckedContinuation<Void, Never>] = []
  /// The room's pinned messages, oldest pin first, and the one the banner shows.
  public internal(set) var pinned: [TimelineMessage] = []
  public internal(set) var pinnedIndex = 0
  /// The user may delete other people's messages, as a moderator; loaded with the timeline.
  public private(set) var canRedactOthers = false
  public private(set) var canPin = true
  var meetingLinks = RoomMeetingLinks()
  var canManageMeetings = false
  @ObservationIgnored let saved: (any SavedMessagesRepository)?
  @ObservationIgnored let threadPrefs: (any ThreadPrefsRepository)?
  /// On a thread's screen: what the user chose for it, shared with the web app; `nil` when nothing was chosen.
  var threadPref: ThreadPref?
  /// The commands of the room's bots, loaded with the timeline.
  public private(set) var botCommands: [BotCommand] = []
  @ObservationIgnored let gifs: (any GifRepository)?
  public internal(set) var gifsAvailable = false
  public internal(set) var gifsRuleKnown = false
  public internal(set) var gifsRuleUnanswered = false
  public internal(set) var gifsOff = true {
    didSet { if gifsOff != oldValue { rebuildRows() } }
  }
  @ObservationIgnored let drive: DriveAccess?
  public internal(set) var driveAvailable = false
  public internal(set) var isOpeningDrive = false
  public internal(set) var stickerPacks: [StickerPack] = []
  let presenceDots = PerKeyState<Presence.Dot>()
  public internal(set) var emotes: [Emote] = []
  let translations = PerKeyState<MessageTranslation>()
  let shownPreviews = PerKeyState<LinkPreview>()
  let previewsWithoutCard = PerKeyState<Bool>()
  @ObservationIgnored var translationSources: [String: String] = [:]
  let transcriptions = PerKeyState<MessageTranscription>()
  @ObservationIgnored var transcriber: any VoiceTranscribing = SpeechTranscriber()
  public internal(set) var canSchedule = false
  public internal(set) var scheduled: [ScheduledMessage] = []
  let emoteImages = PerKeyState<UIImage>()
  @ObservationIgnored var emoteLoads: Set<String> = []
  @ObservationIgnored var emotesOnScreen: [String: Int] = [:]
  @ObservationIgnored var reservedPreviews: Set<String> = []
  @ObservationIgnored var presenceFetchedAt: [String: ContinuousClock.Instant] = [:]

  /// The message whose edit history the sheet shows.
  public var historyMessage: TimelineMessage?
  /// The message whose details the info sheet shows (Flutter `EventInfoDialog`).
  public var infoMessage: TimelineMessage?
  var calendarDraft: CalendarEventDraft?
  /// The files a message menu's Share downloaded; the share sheet also saves them to Photos or Files.
  var sharedFiles: DownloadedFiles?
  /// Share is downloading; the screen shows a spinner until the sheet opens.
  var isPreparingShare = false
  @ObservationIgnored let pictureCopier = PictureCopier()

  /// The event ids of this room's messages the user saved.
  public internal(set) var savedEventIds: Set<String> = []

  /// Members whose identity changed, for the banner above the timeline.
  public private(set) var identityWarnings: [IdentityWarning] = []

  /// Accepts a member's new identity; the banner goes away.
  public func accept(_ warning: IdentityWarning) async {
    do {
      try await repository.accept(warning)
      withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
        identityWarnings.removeAll { $0.userId == warning.userId }
      }
    } catch {
      errorMessage = localized("Could not update \(warning.name)'s identity.")
    }
  }

  /// The room that replaced this one; the composer gives way to a banner that opens it.
  public private(set) var successorRoomId: String?
  /// The other person of this direct chat, when the user blocked them; the composer gives way to Unblock.
  public internal(set) var blockedUserId: String?
  /// The user may post in this room; in a Broadcast only moderators do, and the composer gives way to a note.
  public private(set) var canSendMessages = true
  var unsentVoice: VoiceRecorder.Recording?
  @ObservationIgnored var releaseVoiceNote: (@Sendable () -> Void)?
  @ObservationIgnored var isClosedThread = false

  /// The other person of this direct chat, when it has one.
  @ObservationIgnored var directUserId: String?
  @ObservationIgnored let blocking: Blocking?

  /// The account's block list, as the room needs it.
  public struct Blocking: Sendable {
    public let isBlocked: @Sendable (String) async -> Bool
    public let unblock: @Sendable (String) async -> Bool

    public init(
      isBlocked: @escaping @Sendable (String) async -> Bool,
      unblock: @escaping @Sendable (String) async -> Bool
    ) {
      self.isBlocked = isBlocked
      self.unblock = unblock
    }
  }
  /// A short confirmation shown after an action ("Forwarded").
  public private(set) var toast: String?
  /// The message a long press lifted into the actions layer; while it is set, taps on pictures do nothing, so the
  /// finger lifting after the long press does not also open the picture.
  var focus: MessageFocus? {
    didSet { if focus != nil { readerEngaged() } }
  }
  var actionRequest: MessageActionRequest?
  var sendFailureId: String?
  var sendFailureError: String?
  @ObservationIgnored var verifiesAfterSendFailure = false
  /// A message to scroll to once the timeline first shows (the room was opened from a link to it).
  @ObservationIgnored public var pendingEventId: String?
  @ObservationIgnored var pendingShare: IncomingShare?

  var place: FocusedPlace?
  public internal(set) var timelineEpoch = 0
  @ObservationIgnored var live = LiveTimelineState()
  @ObservationIgnored var placeFeed: Task<Void, Never>?
  @ObservationIgnored var jumpSequence = 0
  @ObservationIgnored var isTimelineClosed = false
  @ObservationIgnored var isLoadingNewer = false
  public internal(set) var isOpeningPlace = false

  public internal(set) var unread = UnreadState()
  var unreadTarget: String?
  var isFindingUnread = false
  @ObservationIgnored var capturesReadPosition = true
  @ObservationIgnored var sentReceipts = false
  @ObservationIgnored var isTimelineShown = false
  @ObservationIgnored var isLeft = false
  @ObservationIgnored var isOnScreen = false
  @ObservationIgnored var unreadVisit = 0
  @ObservationIgnored var now: () -> Date = { Date() }
  @ObservationIgnored var isHoldingForUnread = false
  @ObservationIgnored var heldItems: [TimelineItem]?
  @ObservationIgnored var unreadDeadline: Task<Void, Never>?
  @ObservationIgnored var unreadPaging: Task<Void, Never>?
  public var unreadHoldLimit: Duration = .seconds(1)
  @ObservationIgnored var waitForUnreadLimit: (Duration) async -> Void = { limit in
    try? await Task.sleep(for: limit)
  }
  @ObservationIgnored var isSeekingPlace = false
  @ObservationIgnored var readerActions = 0
  @ObservationIgnored var actionsAtHold = 0
  @ObservationIgnored var awaitsFirstUnread = false
  @ObservationIgnored var leftWhileSeeking = false
  @ObservationIgnored var isVoiceOverRunning: @MainActor () -> Bool = {
    UIAccessibility.isVoiceOverRunning
  }
  @ObservationIgnored var seekDeadline: Task<Void, Never>?
  @ObservationIgnored var keepsStoredPlace = false
  @ObservationIgnored var isPlacingRestore = false
  var seekLimit: Duration = .seconds(5)
  @ObservationIgnored var waitForSeekLimit: (Duration) async -> Void = { limit in
    try? await Task.sleep(for: limit)
  }

  @ObservationIgnored let repository: any TimelineRepository
  /// Loads the pictures and files of messages.
  @ObservationIgnored public let media: any MediaRepository
  @ObservationIgnored var mediaGate: MediaGate
  @ObservationIgnored var images = DecodedImageCache.shared
  @ObservationIgnored let detailsRepository: (any RoomDetailsRepository)?
  @ObservationIgnored private let onLeft: @MainActor () -> Void
  /// The rooms a message can be forwarded to: the chat list's, given by the app (ADR 0005).
  @ObservationIgnored public let forwardTargets: @MainActor () -> [RoomSummary]
  /// The app's people picker, passed on to the details page.
  @ObservationIgnored private let invitePeople: InvitePeople?
  @ObservationIgnored private let contentTimeline: ContentTimeline?
  @ObservationIgnored private let openDirectChat: (@MainActor (String) async -> Bool)?
  @ObservationIgnored private let search: (any RoomSearchRepository)?
  /// Link previews from the homeserver; `nil` shows links without a card.
  @ObservationIgnored private let linkPreviews: (any LinkPreviewRepository)?
  /// Why encrypted messages may not show on this device, for the banner above the timeline; `nil` hides it.
  public private(set) var sessionWarning: SessionWarning?
  @ObservationIgnored private let checkSession: (@Sendable () async -> SessionWarning?)?
  /// Which room events the chat shows, from Settings; the rows follow a change at once.
  @ObservationIgnored let display: @MainActor () -> ChatDisplaySettings
  /// The banner's action: the app opens Privacy & Security, where the session is verified or the key entered.
  @ObservationIgnored public var onFixSession: (@MainActor () -> Void)?
  @ObservationIgnored public var personVerification: (any PersonVerification)?
  public internal(set) var isArchived: Bool
  @ObservationIgnored let rejoinRoom: (@MainActor () async -> Bool)?
  public internal(set) var isRejoining = false
  @ObservationIgnored private(set) var startCount = 0
  @ObservationIgnored var typingClock: any TypingClock = SleepTypingClock()
  @ObservationIgnored var typingNotices: TypingNotices?

  /// The quick reactions of the Flutter message menu.
  public static let quickReactions = ["👍", "❤️", "😂", "😮", "😢", "🙏"]

  /// The tapback bar: the user's recent reactions first, then the defaults, six in all.
  public internal(set) var reactionBar: [String] = RoomViewModel.quickReactions

  public init(
    roomId: String, roomName: String, roomAvatar: MediaReference? = nil,
    repository: any TimelineRepository, media: any MediaRepository,
    details: (any RoomDetailsRepository)? = nil, onLeft: @escaping @MainActor () -> Void = {},
    forwardTargets: @escaping @MainActor () -> [RoomSummary] = { [] },
    invitePeople: InvitePeople? = nil,
    contentTimeline: ContentTimeline? = nil,
    openDirectChat: (@MainActor (String) async -> Bool)? = nil,
    search: (any RoomSearchRepository)? = nil,
    isArchived: Bool = false, rejoin: (@MainActor () async -> Bool)? = nil,
    linkPreviews: (any LinkPreviewRepository)? = nil,
    checkSession: (@Sendable () async -> SessionWarning?)? = nil,
    display: @escaping @MainActor () -> ChatDisplaySettings = { ChatDisplaySettings() },
    blocking: Blocking? = nil,
    saved: (any SavedMessagesRepository)? = nil,
    threadTimeline: ThreadTimeline? = nil, threadRootId: String? = nil,
    threadPrefs: (any ThreadPrefsRepository)? = nil,
    scrollMemory: TimelineScrollMemory? = nil,
    gifs: (any GifRepository)? = nil,
    drive: DriveAccess? = nil,
    knockRequests: (any KnockRequestsRepository)? = nil,
    mediaPreviews: (any MediaPreviewRepository)? = nil, dataSaver: DataSaver? = nil
  ) {
    mediaGate = MediaGate(repository: mediaPreviews, dataSaver: dataSaver)
    self.gifs = gifs
    self.drive = drive
    self.scrollMemory = scrollMemory
    self.threadPrefs = threadPrefs
    self.threadTimeline = threadTimeline
    self.threadRootId = threadRootId
    self.saved = saved
    self.blocking = blocking
    self.display = display
    self.checkSession = checkSession
    self.linkPreviews = linkPreviews
    self.search = search
    self.isArchived = isArchived
    self.rejoinRoom = rejoin
    self.invitePeople = invitePeople
    self.contentTimeline = contentTimeline
    self.openDirectChat = openDirectChat
    self.forwardTargets = forwardTargets
    self.roomId = roomId
    self.roomName = roomName
    self.roomAvatar = roomAvatar
    self.repository = repository
    self.media = media
    self.detailsRepository = details
    self.onLeft = onLeft
    if threadRootId == nil, let knockRequests {
      joinRequests = JoinRequestsViewModel(
        roomId: roomId, repository: knockRequests, media: media)
    }
  }

  public private(set) var joinRequests: JoinRequestsViewModel?

  var hasThreadTimelines: Bool { threadTimeline != nil }

  /// The screen of one thread of this room: the same room, on that thread's timeline, where what is sent goes into
  /// the thread. It has no thread of its own and no room search.
  func makeThread(root eventId: String) -> RoomViewModel? {
    guard let threadTimeline else { return nil }
    let thread = RoomViewModel(
      roomId: roomId, roomName: roomName, roomAvatar: roomAvatar,
      repository: threadTimeline(eventId), media: media, details: detailsRepository, onLeft: onLeft,
      forwardTargets: forwardTargets, invitePeople: invitePeople, contentTimeline: nil,
      openDirectChat: openDirectChat, search: nil, isArchived: isArchived, rejoin: nil,
      linkPreviews: linkPreviews, checkSession: nil, display: display, blocking: blocking,
      saved: saved, threadTimeline: nil, threadRootId: eventId, threadPrefs: threadPrefs,
      gifs: gifs, drive: drive, knockRequests: nil)
    thread.onFixSession = onFixSession
    thread.mediaGate = mediaGate
    return thread
  }

  /// The details page of this room, or `nil` when the app gave no details repository.
  public func makeDetails() -> RoomDetailsViewModel? {
    detailsRepository.map {
      RoomDetailsViewModel(
        roomId: roomId, repository: $0, onLeft: onLeft, invitePeople: invitePeople,
        media: media, contentTimeline: contentTimeline, openDirectChat: openDirectChat,
        block: { [repository, images] userId in
          do {
            try await repository.ignore(userId: userId)
            images.removeAll()
            return true
          } catch {
            return false
          }
        }, joinRequests: joinRequests)
    }
    .map { details in
      details.mediaGate = mediaGate
      details.personVerification = personVerification
      details.onGifsChanged = { [weak self] enabled in
        Task { await self?.gifsChanged(enabled: enabled) }
      }
      return details
    }
  }

  /// The link a text message shows a card for (Flutter `TwakeLinkPreview`): its first web link, but not a Matrix
  /// link, which opens a chat in the app instead of a page.
  static func previewLink(of message: TimelineMessage) -> URL? {
    guard case .text(let text) = message.body else { return nil }
    return previewLink(in: message.linkSource(text))
  }

  static func previewLink(in text: String) -> URL? {
    guard let url = RoomContentViewModel.firstLink(in: text) else { return nil }
    let host = url.host()?.lowercased() ?? ""
    return host == "matrix.to" ? nil : url
  }

  /// Asks again whether this session can read encrypted messages; the screen calls it when it shows and when the app
  /// comes back, and the app after Privacy & Security closes.
  public func refreshSessionWarning() async {
    guard let checkSession else { return }
    let warning = await checkSession()
    guard warning != sessionWarning else { return }
    withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { sessionWarning = warning }
  }

  func shownPreview(of url: URL) -> LinkPreview? {
    shownPreviews[url.absoluteString]
  }

  func loadLinkPreview(of url: URL) async {
    guard shownPreview(of: url) == nil, mediaGate.network.downloadsMedia, let linkPreviews else {
      return
    }
    let preview = await linkPreviews.preview(of: url, inRoom: roomId)
    guard !Task.isCancelled else { return }
    let key = url.absoluteString
    previewsWithoutCard[key] = preview == nil
    guard let preview else { return }
    let isReserved = reservedPreviews.contains(key)
    withAnimation(isReserved ? nil : .easeOut(duration: 0.2)) { shownPreviews[key] = preview }
  }

  func reservedCardHeight(of url: URL, width: CGFloat) -> CGFloat? {
    let key = url.absoluteString
    guard previewsWithoutCard[key] != true, mediaGate.network.downloadsMedia,
      let height = linkPreviews?.cardHeight(of: url, inRoom: roomId, width: Double(width))
    else { return nil }
    reservedPreviews.insert(key)
    return CGFloat(height)
  }

  func noteCardHeight(_ height: CGFloat, of url: URL, width: CGFloat) {
    linkPreviews?.noteCardHeight(Double(height), of: url, inRoom: roomId, width: Double(width))
  }

  /// Whether the app gave a way to search inside the room.
  public var canSearch: Bool { search != nil || contentTimeline != nil }

  /// The search inside this room, or `nil` when the app gave no way to search.
  public func makeSearch() -> RoomSearchViewModel? {
    guard canSearch else { return nil }
    return RoomSearchViewModel(
      roomId: roomId, server: search, textTimeline: contentTimeline?(.text),
      isEncrypted: { [detailsRepository, roomId] in
        // Unknown counts as encrypted: the device search works in every chat.
        (try? await detailsRepository?.details(roomId: roomId))?.isEncrypted ?? true
      })
  }

  /// Opens the timeline and follows it until the calling task is cancelled (the screen goes away); then closes it.
  /// How long to wait after a `roomNotFound` or `unavailable` before opening the timeline again (cold start, #84).
  public var openRetryDelays: [Duration] = [.seconds(1), .seconds(2), .seconds(4)]

  public func start() async {
    startCount += 1
    let thisStart = startCount
    var keepsShownRows = false
    if case .loaded(let shown) = state, !shown.isEmpty {
      keepsShownRows = true
    } else {
      state = .loading
    }
    let items: AsyncStream<[TimelineItem]>
    isOpeningTimeline = true
    do {
      defer { timelineOpened() }
      items = try await openTimeline()
    } catch {
      if thisStart == startCount { state = .failed(localized("Could not open this chat.")) }
      return
    }
    let previews = Task { [mediaGate, repository] in
      await mediaGate.follow(joinRuleOf: repository)
    }
    defer { previews.cancel() }
    let network = Task { [mediaGate] in await mediaGate.followNetwork() }
    defer { network.cancel() }
    isTimelineClosed = false
    stopUnreadHold()
    await prepareUnread()
    guard thisStart == startCount else { return }
    if case .loading = state { keepsShownRows = false }
    await retryDecryption()
    guard thisStart == startCount else { return }
    let changes = await repository.roomChanges()
    guard thisStart == startCount else { return }
    let pinUpdates = await repository.pinnedUpdates()
    guard thisStart == startCount else { return }
    let typing = Task { [repository] in
      for await names in await repository.typingMembers() {
        await MainActor.run { withTypingAnimation { self.typingNames = names } }
      }
    }
    defer { typing.cancel() }
    let identities = Task { [repository] in
      for await warnings in await repository.identityWarnings() {
        await MainActor.run {
          withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            self.identityWarnings = warnings
          }
        }
      }
    }
    defer { identities.cancel() }
    let gifRule = Task { [weak self] in
      await self?.followGifRule()
    }
    defer { gifRule.cancel() }
    let roomState = Task { [weak self] in
      await self?.loadRoomState()
      for await _ in changes {
        await self?.loadRoomState()
        await self?.loadRoomPrivacy()
      }
    }
    defer { roomState.cancel() }
    let pins = Task { [weak self] in
      for await list in pinUpdates { self?.show(pinned: list) }
    }
    defer { pins.cancel() }
    // The draft left in this room, here or on another device, comes back in the composer.
    var restoring: Task<Void, Never>?
    if SendTurns.isBusy(roomId) {
      restoring = Task { [weak self] in await self?.restoreSavedDraft(afterSending: true) }
    } else {
      await restoreSavedDraft(afterSending: false)
    }
    defer { restoring?.cancel() }
    // What decorates the room loads beside the timeline, so the messages show without waiting for it (one of these
    // asks the server).
    let extras = Task { [weak self] in
      guard let self else { return }
      async let reactions: Void = loadRecentReactions()
      async let saved: Void = loadSaved()
      async let threadPref: Void = loadThreadPref()
      async let stickers: Void = loadStickerPacks()
      async let emotes: Void = loadEmotes()
      async let scheduling: Void = loadScheduleCapability()
      async let driveAvailability: Void = loadDriveAvailability()
      let commands = await repository.botCommands()
      _ = await (
        reactions, saved, threadPref, stickers, emotes, scheduling, driveAvailability
      )
      botCommands = commands
    }
    defer { extras.cancel() }
    let reopen = Task { [weak self] in
      await self?.reopenPlace()
    }
    defer { reopen.cancel() }
    for await list in items where thisStart == startCount {
      if keepsShownRows, list.isEmpty { continue }
      keepsShownRows = false
      if place == nil {
        forgetGonePictures(in: list)
        forgetRedactedEntries(in: list)
        forgetOutdatedTranslations(in: list)
      }
      receive(list)
    }
    if thisStart == startCount {
      unreadVisit += 1
      stopUnreadHold()
      await markReadOnClose()
      let left = draftToKeep()
      if !left.isEmpty || sendingParts == 0 { await repository.saveDraft(left) }
      await sendsToFinish()
      guard thisStart == startCount else { return }
      let kept = draftToKeep()
      if kept != left, (await repository.loadDraft() ?? "").isEmpty {
        await repository.saveDraft(kept)
      }
      isTimelineClosed = true
      placeFeed?.cancel()
      await place?.timeline.close()
      hideFocusedRows()
      await repository.close()
    }
  }

  func show(_ list: [TimelineItem]) {
    updateUnread(in: list)
    state = .loaded(list)
    if !list.isEmpty { isTimelineShown = true }
    restoreScroll(in: list)
    seekPlace(in: list)
    scheduleMarkRead()
    takePendingJump(in: list)
    if let share = pendingShare {
      pendingShare = nil
      Task { await apply(share) }
    }
  }

  func takePendingJump(in list: [TimelineItem]) {
    guard let target = pendingEventId, !list.isEmpty else { return }
    pendingEventId = nil
    Task { await jump(toEvent: target, maxPages: 50) }
  }

  func cancelMarkRead() {
    markReadTask?.cancel()
  }

  /// Opens the timeline, trying again a few times when the room is not in the store yet (a notification cold start).
  private func openTimeline() async throws(TimelineError) -> AsyncStream<[TimelineItem]> {
    var lastError: TimelineError = .unavailable
    for attempt in 0...openRetryDelays.count {
      do { return try await repository.open() } catch {
        lastError = error
        let canRetry = error == .roomNotFound || error == .unavailable
        guard canRetry, attempt < openRetryDelays.count else { throw error }
        try? await Task.sleep(for: openRetryDelays[attempt])
      }
    }
    throw lastError
  }

  func forgetGonePictures(in list: [TimelineItem]) {
    guard case .loaded(let shown) = state else { return }
    for source in Self.pictureSources(of: shown).subtracting(Self.pictureSources(of: list)) {
      images.remove(source: source)
    }
  }

  func forgetRedactedEntries(in list: [TimelineItem]) {
    for case .message(let message) in list.lazy.map(\.kind) where message.body == .redacted {
      guard let id = message.eventId else { continue }
      translations.remove(id)
      transcriptions.remove(id)
    }
  }

  func forgetOutdatedTranslations(in list: [TimelineItem]) {
    for case .message(let message) in list.lazy.map(\.kind) {
      guard let id = message.eventId, let source = translationSources[id],
        source != Self.translationSource(of: message)
      else { continue }
      translationSources[id] = nil
      translations.remove(id)
    }
  }

  private static func pictureSources(of items: [TimelineItem]) -> Set<String> {
    Set(
      items.lazy.compactMap { item in
        if case .message(let message) = item.kind { message.media?.source } else { nil }
      })
  }

  func loadRoomPrivacy() async {
    await mediaGate.loadPrivacy(from: repository)
  }

  /// Loads a picture (an avatar) as data; `nil` when it fails.
  public func picture(_ reference: MediaReference) async -> Data? {
    try? await media.thumbnail(reference, width: 96, height: 96)
  }

  private struct RowsInput: Equatable {
    var settings: ChatDisplaySettings
    var items: [TimelineItem]?
    var gifsOff: Bool
    var unreadEventId: String?
  }

  func rebuildRows() {
    let settings = display()
    let items: [TimelineItem]?
    if case .loaded(let loaded) = state { items = loaded } else { items = nil }
    let input = RowsInput(
      settings: settings, items: items, gifsOff: gifsOff, unreadEventId: unread.firstEventId)
    guard input != appliedRows else { return }
    let applied = appliedRows
    appliedRows = input
    if let applied, applied.settings == settings, applied.items == items,
      applied.unreadEventId == input.unreadEventId, rowSnapshot?.follow(gifsOff: gifsOff) == true
    {
      return
    }
    if let items {
      let visible = dividingUnread(settings.visible(items))
      if reusesUnchangedRows {
        let reuse = rowSnapshot?.gifsOff == gifsOff ? rowSnapshot : nil
        let published = TimelineRows.publish(visible, gifsOff: gifsOff, reusing: reuse)
        rowCache = published.rows
        rowSnapshot = published
      } else {
        rowCache = makeRows(visible, gifsOff)
        rowSnapshot = nil
      }
    } else {
      rowCache = []
      rowSnapshot = nil
    }
    guard applied?.items != items else { return }
    rowsGeneration += 1
    resumeRowWaiters()
  }

  func waitForRows(after generation: Int, upTo limit: Duration) async {
    guard rowsGeneration == generation else { return }
    let (published, continuation) = AsyncStream<Void>.makeStream()
    let id = UUID()
    rowsWaiters[id] = continuation
    defer { rowsWaiters[id] = nil }
    try? await withTimeout(limit, clock: rowsClock) {
      for await _ in published { return }
    }
  }

  func resumeRowWaiters() {
    for waiter in rowsWaiters.values {
      waiter.yield()
      waiter.finish()
    }
    rowsWaiters = [:]
  }

  func scheduleMarkRead() {
    guard place == nil, isFollowingLive, isSceneActive, isTimelineShown, !unread.isUnreached,
      !isSeekingPlace, !holdsReceiptsForUnseenUnread
    else {
      return
    }
    markReadTask?.cancel()
    let delay = markReadDelay
    markReadTask = Task { [weak self] in
      guard let self else { return }
      await self.waitForMarkRead(delay)
      guard !Task.isCancelled, self.isFollowingLive, self.isSceneActive else { return }
      self.sentReceipts = true
      await self.repository.markAsRead()
    }
  }

  private func updateMarkReadScheduling(wasEligible: Bool) {
    let eligible = isFollowingLive && isSceneActive
    guard eligible != wasEligible else { return }
    if eligible {
      scheduleMarkRead()
    } else {
      markReadTask?.cancel()
    }
  }

  private func markReadOnClose() async {
    let pending = markReadTask
    markReadTask?.cancel()
    markReadTask = nil
    await pending?.value
    guard place == nil, isFollowingLive, isSceneActive, isTimelineShown, !unread.isUnreached,
      !isSeekingPlace, !holdsReceiptsForUnseenUnread
    else {
      return
    }
    sentReceipts = true
    await repository.markAsRead()
  }

  /// Counts sent messages, so the send button and haptics react to each send.
  public internal(set) var sendCount = 0 {
    didSet { readerChose() }
  }

  /// The message the timeline scrolls to (a replied-to message, a pin), then clears.
  var scrollTarget: String?
  /// The row put back at the top of the screen when the chat reopens where it was left, then clears.
  var restoreTarget: String?
  @ObservationIgnored var restoreOffset: Double = 0
  /// Where this room's chats were left; `nil` for a thread, which always opens on its newest message.
  @ObservationIgnored let scrollMemory: TimelineScrollMemory?
  /// The saved position is applied once, to the first messages that show.
  @ObservationIgnored var didRestoreScroll = false
  /// The row that briefly flashes after a jump, so the eye finds it.
  public internal(set) var highlightedEventId: String?
  /// The sheet listing who reacted to, or has seen, a message.
  var peopleSheet: PeopleSheet?

  /// What the people sheet lists.
  struct PeopleSheet: Identifiable {
    let title: String
    let userIds: [String]
    var id: String { title + userIds.joined() }
  }

  /// Picking messages to copy, forward or delete together (Flutter selection mode).
  public internal(set) var isSelectingMessages = false
  /// The picked messages, by event id.
  public internal(set) var selectedMessages: [String: TimelineMessage] = [:]

  func showToast(_ text: String) {
    toast = text
    Task { [weak self] in
      try? await Task.sleep(for: .seconds(2))
      if self?.toast == text { self?.toast = nil }
    }
  }

  /// What the room's details decide about the screen: moderator rights, a successor room, a blocked person.
  func loadRoomState() async {
    guard let detailsRepository,
      let details = try? await detailsRepository.details(roomId: roomId)
    else { return }
    canRedactOthers = details.canRedactOthers
    canPin = details.canPin
    canManageMeetings = details.canManageMeetings
    directUserId = details.directUserId
    isEncrypted = details.isEncrypted
    canNotifyRoom = details.canNotifyRoom
    isDirect = details.isDirect
    isBroadcast = details.isBroadcast
    memberCount = details.isDirect ? nil : details.joinedMemberCount
    // A notification may have opened this screen with a placeholder name ("Chat" / the alert title).
    if !details.name.isEmpty { roomName = details.name }
    roomAvatar = details.avatar
    var blocked: String?
    if let userId = details.directUserId, let blocking, await blocking.isBlocked(userId) {
      blocked = userId
    }
    withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
      canSendMessages = details.canSendMessages
      successorRoomId = details.successorRoomId
      blockedUserId = blocked
    }
  }

  public internal(set) var presenceLine: String?

  /// The user may notify everyone in the room, so the mention list offers `@room`.
  public private(set) var canNotifyRoom = false {
    didSet { updateMentionSuggestions() }
  }

  var isDirect = false
  var isBroadcast = false

  /// The room is encrypted: the header shows a lock beside the name, as the Flutter app does.
  public private(set) var isEncrypted = false

  /// How many people are in a group; `nil` in a direct chat or before the room's details load.
  public private(set) var memberCount: Int?
}

/// Runs a change to the typing names with the animation the indicator uses.
@MainActor private func withTypingAnimation(_ change: () -> Void) {
  withAnimation(.spring(response: 0.3, dampingFraction: 0.8), change)
}
