import Domain
import Foundation
import os

/// A hand-written `TimelineRepository` for tests (ADR 0010): records each call and answers with the scripted result.
/// `publish(_:)` sends a new list to the stream `open()` returned.
public final class FakeTimelineRepository: TimelineRepository, @unchecked Sendable {
  public var roomMeetings: (any RoomMeetingsRepository)?
  public enum Call: Equatable, Sendable {
    case open, loadOlder
    case send(String)
    case emote(String)
    case reply(String, String)
    case edit(String, EditedMessage)
    case redact(String)
    case toggleReaction(String, String)
    case markAsRead, close
    case focus(String)
    case attachment(OutgoingAttachment)
    case typing(Bool)
    case pin(Bool, String)
    case forward(String, String)
    case report(String, String?)
    case retry(String)
    case retryDecryption([String])
    case discard(String)
    case resolve(String, SendResolution)
    case ignore(String)
    case createPoll(PollDraft)
    case location(LocationShare, String?)
    case vote([String], String)
    case endPoll(String)
    case acceptIdentity(String)
    case command(String, String)
    case sticker(String)
    case schedule(String, Date, String?)
    case cancelScheduled(String)
    case sendScheduledNow(String)
  }

  /// What `botCommands()` answers.
  public var commands: [BotCommand] {
    get { lock.withLock { _commands } }
    set { lock.withLock { _commands = newValue } }
  }
  private var _commands: [BotCommand] = []

  public func botCommands() async -> [BotCommand] { commands }

  public var gifsOn: Bool {
    get { lock.withLock { _gifsOn } }
    set { lock.withLock { _gifsOn = newValue } }
  }
  private var _gifsOn = true

  public func gifsEnabled() async -> Bool? {
    await beforeGifRule?()
    return isGifRuleUnknown ? rememberedGifs : gifsOn
  }

  public func rememberedGifRule() async -> Bool? { rememberedGifs }

  public var privateJoinRule: Bool {
    get { lock.withLock { _privateJoinRule } }
    set { lock.withLock { _privateJoinRule = newValue } }
  }
  private var _privateJoinRule = false

  public func hasPrivateJoinRule() async -> Bool { privateJoinRule }

  public var rememberedGifs: Bool? {
    get { lock.withLock { _rememberedGifs } }
    set { lock.withLock { _rememberedGifs = newValue } }
  }
  private var _rememberedGifs: Bool?

  public var beforeGifRule: (@Sendable () async -> Void)? {
    get { lock.withLock { _beforeGifRule } }
    set { lock.withLock { _beforeGifRule = newValue } }
  }
  private var _beforeGifRule: (@Sendable () async -> Void)?

  public var isGifRuleUnknown: Bool {
    get { lock.withLock { _isGifRuleUnknown } }
    set { lock.withLock { _isGifRuleUnknown = newValue } }
  }
  private var _isGifRuleUnknown = false

  private var gifRuleContinuation: AsyncStream<Void>.Continuation?

  public var isFollowingGifRule: Bool { lock.withLock { gifRuleContinuation != nil } }

  public func changeGifRule() {
    let continuation = lock.withLock { gifRuleContinuation }
    continuation?.yield()
  }

  public func gifRuleChanges() async -> AsyncStream<Void> {
    let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    lock.withLock { gifRuleContinuation = continuation }
    return stream
  }

  public var gifsOffRooms: Set<String> {
    get { lock.withLock { _gifsOffRooms } }
    set { lock.withLock { _gifsOffRooms = newValue } }
  }
  private var _gifsOffRooms: Set<String> = []

  public var gifsUnknownRooms: Set<String> {
    get { lock.withLock { _gifsUnknownRooms } }
    set { lock.withLock { _gifsUnknownRooms = newValue } }
  }
  private var _gifsUnknownRooms: Set<String> = []

  public func gifsEnabled(in roomId: String) async -> Bool? {
    gifsUnknownRooms.contains(roomId) ? nil : !gifsOffRooms.contains(roomId)
  }

  public var packs: [StickerPack] {
    get { lock.withLock { _packs } }
    set { lock.withLock { _packs = newValue } }
  }
  private var _packs: [StickerPack] = []

  public func stickerPacks() async -> [StickerPack] { packs }

  public var emoteList: [Emote] {
    get { lock.withLock { _emoteList } }
    set { lock.withLock { _emoteList = newValue } }
  }
  private var _emoteList: [Emote] = []

  public func emotes() async -> [Emote] { emoteList }

  public var schedulingOn: Bool {
    get { lock.withLock { _schedulingOn } }
    set { lock.withLock { _schedulingOn = newValue } }
  }
  private var _schedulingOn = false

  public var scheduleResult: Result<Void, ScheduleError> {
    get { lock.withLock { _scheduleResult } }
    set { lock.withLock { _scheduleResult = newValue } }
  }
  private var _scheduleResult: Result<Void, ScheduleError> = .success(())

  public var scheduledList: [ScheduledMessage] {
    get { lock.withLock { _scheduledList } }
    set { lock.withLock { _scheduledList = newValue } }
  }
  private var _scheduledList: [ScheduledMessage] = []

  public var updatesScheduled = true

  public func canSchedule() async -> Bool { schedulingOn }

  public func schedule(text: String, at date: Date, replyTo: String?) async throws(ScheduleError) {
    record(.schedule(text, date, replyTo))
    try scheduleResult.get()
    lock.withLock {
      _scheduledList.append(
        ScheduledMessage(id: "d\(_scheduledList.count)", text: text, sendAt: date, replyTo: replyTo)
      )
    }
  }

  public var scheduledLoads: Int {
    lock.withLock { _scheduledLoads }
  }
  private var _scheduledLoads = 0

  public func scheduledMessages() async -> [ScheduledMessage] {
    lock.withLock { _scheduledLoads += 1 }
    return scheduledList
  }

  public func cancelScheduled(id: String) async -> Bool {
    record(.cancelScheduled(id))
    guard updatesScheduled else { return false }
    lock.withLock { _scheduledList.removeAll { $0.id == id } }
    return true
  }

  public func sendScheduledNow(id: String) async -> Bool {
    record(.sendScheduledNow(id))
    guard updatesScheduled else { return false }
    lock.withLock { _scheduledList.removeAll { $0.id == id } }
    return true
  }

  public func send(sticker: Sticker) async throws(TimelineError) {
    record(.sticker(sticker.id))
    try actionResult.get()
  }

  /// What `threads()` answers.
  public var threadEntries: [ThreadListEntry] {
    get { lock.withLock { _threadEntries } }
    set { lock.withLock { _threadEntries = newValue } }
  }
  private var _threadEntries: [ThreadListEntry] = []

  public func threads() async -> [ThreadListEntry] { threadEntries }

  public func send(command: BotCommand, text: String) async throws(TimelineError) {
    record(.command(command.name, text))
    try actionResult.get()
  }

  public var onResolve: (@Sendable () async -> Void)? {
    get { lock.withLock { _onResolve } }
    set { lock.withLock { _onResolve = newValue } }
  }
  private var _onResolve: (@Sendable () async -> Void)?

  private let lock = NSLock()
  private var _calls: [Call] = []
  private var _openResult: Result<Void, TimelineError> = .success(())
  private var _actionResult: Result<Void, TimelineError> = .success(())
  private var _reachesStart = false
  private var continuation: AsyncStream<[TimelineItem]>.Continuation?

  public init() {}

  public var calls: [Call] { lock.withLock { _calls } }

  public var openResult: Result<Void, TimelineError> {
    get { lock.withLock { _openResult } }
    set { lock.withLock { _openResult = newValue } }
  }

  /// Scripted results for successive `open()` calls; when this is empty, `openResult` is used.
  public var openResults: [Result<Void, TimelineError>] {
    get { lock.withLock { _openResults } }
    set { lock.withLock { _openResults = newValue } }
  }
  private var _openResults: [Result<Void, TimelineError>] = []

  /// What send, reply, edit, redact and toggleReaction throw, if anything.
  public var actionResult: Result<Void, TimelineError> {
    get { lock.withLock { _actionResult } }
    set { lock.withLock { _actionResult = newValue } }
  }

  /// How long a page takes, for a slow server.
  public var loadOlderDelay: Duration = .zero

  /// What `loadOlder` returns.
  public var reachesStart: Bool {
    get { lock.withLock { _reachesStart } }
    set { lock.withLock { _reachesStart = newValue } }
  }

  public func publish(_ items: [TimelineItem]) {
    let continuation = lock.withLock { self.continuation }
    continuation?.yield(items)
  }

  public func finish() {
    let continuation = lock.withLock { self.continuation }
    continuation?.finish()
  }

  private func record(_ call: Call) {
    lock.withLock { _calls.append(call) }
  }

  private var _position: ReadPosition?

  public var position: ReadPosition? {
    get { lock.withLock { _position } }
    set { lock.withLock { _position = newValue } }
  }

  public func readPosition() async -> ReadPosition? { position }

  private var _beforeOpen: (@Sendable () async -> Void)?

  public var beforeOpen: (@Sendable () async -> Void)? {
    get { lock.withLock { _beforeOpen } }
    set { lock.withLock { _beforeOpen = newValue } }
  }

  public func open() async throws(TimelineError) -> AsyncStream<[TimelineItem]> {
    let hold = lock.withLock {
      let hold = _beforeOpen
      _beforeOpen = nil
      return hold
    }
    await hold?()
    let queued: Result<Void, TimelineError>? = lock.withLock {
      guard !_openResults.isEmpty else { return nil }
      return _openResults.removeFirst()
    }
    let outcome = queued ?? openResult
    if case .failure(let error) = outcome {
      record(.open)
      throw error
    }
    let (stream, continuation) = AsyncStream<[TimelineItem]>.makeStream()
    lock.withLock { self.continuation = continuation }
    record(.open)
    return stream
  }

  public var beforeOlderAnswers: (@Sendable () async -> Void)?

  public func loadOlder() async throws(TimelineError) -> Bool {
    record(.loadOlder)
    await beforeOlderAnswers?()
    let delay = lock.withLock { loadOlderDelay }
    if delay > .zero { try? await Task.sleep(for: delay) }
    return reachesStart
  }

  public var beforeTextSent: (@Sendable (String) async -> Void)?
  public var beforeEditSent: (@Sendable () async -> Void)?
  private let textResults = OSAllocatedUnfairLock(initialState: [Result<Void, TimelineError>]())

  public func failTexts(_ results: [Result<Void, TimelineError>]) {
    textResults.withLock { $0 = results }
  }

  private func textResult() -> Result<Void, TimelineError> {
    textResults.withLock { $0.isEmpty ? nil : $0.removeFirst() } ?? actionResult
  }

  public func send(text: String) async throws(TimelineError) {
    record(.send(text))
    await beforeTextSent?(text)
    try textResult().get()
  }

  public var reportedUploadProgress: [Double] = []
  public var reportedQueuedUploadProgress: [Double] = []
  public var beforeAttachmentSent: (@Sendable () async -> Void)?

  private let held = OSAllocatedUnfairLock(initialState: 0)

  public var heldSends: Int { held.withLock { $0 } }

  private let voiceNotes = OSAllocatedUnfairLock(initialState: 0)

  public var voiceNotesHeld: Int { voiceNotes.withLock { $0 } }

  public func holdVoiceNote() -> @Sendable () -> Void {
    voiceNotes.withLock { $0 += 1 }
    return { [voiceNotes] in voiceNotes.withLock { $0 -= 1 } }
  }

  public func holdSend() -> @Sendable () -> Void {
    held.withLock { $0 += 1 }
    return { [held] in held.withLock { $0 -= 1 } }
  }

  public func sendAttachment(
    _ attachment: OutgoingAttachment, progress: @escaping UploadProgress
  ) async throws(TimelineError) {
    record(.attachment(attachment))
    reportedUploadProgress.forEach(progress)
    await beforeAttachmentSent?()
    try actionResult.get()
  }

  public func sendAttachment(
    _ attachment: OutgoingAttachment, progress: @escaping UploadProgress, uploaded: UploadProgress?
  ) async throws(TimelineError) {
    for fraction in reportedQueuedUploadProgress { uploaded?(fraction) }
    try await sendAttachment(attachment, progress: progress)
  }

  public var beforeTyping: (@Sendable () async -> Void)?

  public func setTyping(_ isTyping: Bool) async {
    await beforeTyping?()
    record(.typing(isTyping))
  }

  private var _pinned: [TimelineMessage] = []

  public var pinned: [TimelineMessage] {
    get { lock.withLock { _pinned } }
    set {
      let continuation = lock.withLock {
        _pinned = newValue
        return pinsContinuation
      }
      continuation?.yield(newValue)
    }
  }

  private var pinsContinuation: AsyncStream<[TimelineMessage]>.Continuation?
  private var changesContinuation: AsyncStream<Void>.Continuation?

  public var isFollowingPins: Bool { lock.withLock { pinsContinuation != nil } }
  public var isFollowingRoom: Bool { lock.withLock { changesContinuation != nil } }

  public func changeRoom() {
    let continuation = lock.withLock { changesContinuation }
    continuation?.yield()
  }

  public func pinnedUpdates() async -> AsyncStream<[TimelineMessage]> {
    let (stream, continuation) = AsyncStream<[TimelineMessage]>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    continuation.onTermination = { [weak self] _ in
      self?.lock.withLock { self?.pinsContinuation = nil }
    }
    let current = lock.withLock {
      pinsContinuation = continuation
      return _pinned
    }
    continuation.yield(current)
    return stream
  }

  public func roomChanges() async -> AsyncStream<Void> {
    let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    continuation.onTermination = { [weak self] _ in
      self?.lock.withLock { self?.changesContinuation = nil }
    }
    lock.withLock { changesContinuation = continuation }
    return stream
  }

  public func setPinned(_ pinned: Bool, eventId: String) async throws(TimelineError) {
    record(.pin(pinned, eventId))
    try actionResult.get()
  }

  private var _draft: String?
  private var _savedDrafts: [String] = []

  /// The draft the fake keeps.
  public var draft: String? {
    get { lock.withLock { _draft } }
    set { lock.withLock { _draft = newValue } }
  }

  public func loadDraft() async -> String? { draft }
  public var savedDrafts: [String] { lock.withLock { _savedDrafts } }

  public func saveDraft(_ text: String) async {
    lock.withLock { _savedDrafts.append(text) }
    draft = text.isEmpty ? nil : text
  }

  public var forwardFailures: [String: TimelineError] {
    get { lock.withLock { _forwardFailures } }
    set { lock.withLock { _forwardFailures = newValue } }
  }
  private var _forwardFailures: [String: TimelineError] = [:]

  public func forwardContent(eventId: String) async throws(TimelineError) -> ForwardContent {
    ForwardContent(eventType: "m.room.message", json: Data(eventId.utf8))
  }

  public func forward(_ content: ForwardContent, to roomId: String) async throws(TimelineError) {
    record(.forward(String(decoding: content.json, as: UTF8.self), roomId))
    if let failure = forwardFailures[roomId] { throw failure }
    try actionResult.get()
  }

  private var typingContinuation: AsyncStream<[String]>.Continuation?

  /// Whether someone follows `typingMembers()`; a test waits for it before it publishes.
  public var isFollowingTyping: Bool { lock.withLock { typingContinuation != nil } }

  /// Sends the names typing now to the stream `typingMembers()` returned.
  public func publishTyping(_ names: [String]) {
    let continuation = lock.withLock { typingContinuation }
    continuation?.yield(names)
  }

  public func typingMembers() async -> AsyncStream<[String]> {
    let (stream, continuation) = AsyncStream<[String]>.makeStream()
    lock.withLock { typingContinuation = continuation }
    return stream
  }

  public func reply(text: String, to eventId: String) async throws(TimelineError) {
    record(.reply(text, eventId))
    await beforeTextSent?(text)
    try textResult().get()
  }

  public func edit(eventId: String, content: EditedMessage) async throws(TimelineError) {
    record(.edit(eventId, content))
    await beforeEditSent?()
    try actionResult.get()
  }

  public func redact(eventId: String) async throws(TimelineError) {
    record(.redact(eventId))
    try actionResult.get()
  }

  public func toggleReaction(_ key: String, on eventId: String) async throws(TimelineError) {
    record(.toggleReaction(key, eventId))
    try actionResult.get()
  }

  public func send(emote text: String) async throws(TimelineError) {
    record(.emote(text))
    try actionResult.get()
  }

  public func retrySend(transactionId: String) async { record(.retry(transactionId)) }

  public var onRetryDecryption: (@Sendable ([String]) -> Void)?

  public func retryDecryption(sessionIds: [String]) async {
    record(.retryDecryption(sessionIds))
    let hook = lock.withLock { onRetryDecryption }
    hook?(sessionIds)
  }

  public func discardUnsent(transactionId: String) async throws(TimelineError) {
    record(.discard(transactionId))
    try actionResult.get()
  }

  public func resolve(transactionId: String, action: SendResolution) async throws(TimelineError) {
    record(.resolve(transactionId, action))
    await onResolve?()
    try actionResult.get()
  }

  public func sendLocation(
    _ location: LocationShare, replyTo eventId: String?
  ) async throws(TimelineError) {
    record(.location(location, eventId))
    try actionResult.get()
  }

  public func createPoll(_ draft: PollDraft) async throws(TimelineError) {
    record(.createPoll(draft))
    try actionResult.get()
  }

  public func vote(_ answerIds: [String], in pollEventId: String) async throws(TimelineError) {
    record(.vote(answerIds, pollEventId))
    try actionResult.get()
  }

  public func accept(_ warning: IdentityWarning) async throws(TimelineError) {
    record(.acceptIdentity(warning.userId))
    try actionResult.get()
  }

  public func endPoll(_ pollEventId: String) async throws(TimelineError) {
    record(.endPoll(pollEventId))
    try actionResult.get()
  }

  public func report(eventId: String, reason: String?) async throws(TimelineError) {
    record(.report(eventId, reason))
    try actionResult.get()
  }

  private var _focused: [String: [FakeFocusedTimeline]] = [:]
  private var _beforeFocus: [String: @Sendable () async -> Void] = [:]

  public func script(_ timeline: FakeFocusedTimeline, on eventId: String) {
    lock.withLock { _focused[eventId, default: []].append(timeline) }
  }

  public func hold(focusOn eventId: String, _ wait: @escaping @Sendable () async -> Void) {
    lock.withLock { _beforeFocus[eventId] = wait }
  }

  private var _refused: Set<String> = []

  public func refuse(focusOn eventId: String) {
    lock.withLock { _ = _refused.insert(eventId) }
  }

  public func focusedTimeline(
    on eventId: String
  ) async throws(TimelineError) -> (any FocusedTimeline)? {
    record(.focus(eventId))
    let wait = lock.withLock { _beforeFocus.removeValue(forKey: eventId) }
    await wait?()
    if lock.withLock({ _refused.contains(eventId) }) { return nil }
    let timeline: FakeFocusedTimeline? = lock.withLock {
      guard _focused[eventId]?.isEmpty == false else { return nil }
      return _focused[eventId]?.removeFirst()
    }
    guard let timeline else { throw .unavailable }
    return timeline
  }

  private let playback = OSAllocatedUnfairLock(
    initialState: (gone: Set<String>(), fails: false, checks: [String]()))

  public func forbidPlayback(_ eventOrSenderId: String) {
    playback.withLock { _ = $0.gone.insert(eventOrSenderId) }
  }

  public func failPlaybackChecks() {
    playback.withLock { $0.fails = true }
  }

  public var playbackChecks: [String] { playback.withLock { $0.checks } }

  public func canStillPlay(eventId: String, senderId: String) async -> VoicePlayability {
    playback.withLock {
      $0.checks.append(eventId)
      if $0.fails { return .unreadable }
      return $0.gone.contains(eventId) || $0.gone.contains(senderId) ? .gone : .playable
    }
  }

  public func ignore(userId: String) async throws(TimelineError) {
    record(.ignore(userId))
    try actionResult.get()
  }

  public func markAsRead() async { record(.markAsRead) }

  public func close() async {
    record(.close)
    finish()
    lock.withLock { gifRuleContinuation }?.finish()
    let streams = lock.withLock { (pinsContinuation, changesContinuation) }
    streams.0?.finish()
    streams.1?.finish()
  }
}
