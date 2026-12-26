import Domain
import Foundation
import SwiftUI

/// The composer: the draft, its formatting, mentions, bot commands, reply and edit modes, and sending text and
/// attachments.
extension RoomViewModel {
  /// The commands the draft's "/" word may become.
  public var commandSuggestions: [BotCommand] {
    Array(BotCommand.matching(draft, in: botCommands).prefix(6))
  }

  /// Writes the command's name in the composer, ready for its arguments.
  public func pick(_ command: BotCommand) {
    draft = "/" + command.name + (command.argumentNames.isEmpty ? "" : " ")
  }

  /// "Alice is typing…", "Alice and Bob are typing…", "Alice and 2 others are typing…", or `nil`.
  public var typingText: String? { TypingText.line(for: typingNames) }

  /// Tells the room the user is typing while the draft has text, and stopped once it is empty.
  public func draftDidChange(from old: String, to new: String) async {
    if new.isEmpty { mentions = [] }
    await notices().draftChanged(to: new)
  }

  public func composerDidLeave() async {
    await notices().stop()
  }

  func settleTyping() async {
    await typingNotices?.settled()
  }

  private func notices() -> TypingNotices {
    if let typingNotices { return typingNotices }
    let created = TypingNotices(clock: typingClock) { [repository] isTyping in
      await repository.setTyping(isTyping)
    }
    typingNotices = created
    return created
  }

  /// Uploads and sends a picked picture, video or file, as a reply when the composer is replying. The file at
  /// `fileURL` must stay until the upload ends; the caller removes it after.
  public func send(
    attachment kind: OutgoingAttachment.Kind, fileURL: URL, mimeType: String?, size: Int?,
    caption: String? = nil, batchId: String? = nil
  ) async {
    if await refusesGif(mimeType: mimeType, fileURL: fileURL) { return }
    beginSend()
    defer { endSend() }
    let reply = takeReply()
    let item = AttachmentLoader.Loaded(
      kind: kind, fileURL: fileURL, mimeType: mimeType, size: size)
    let continued = continuedSend(of: item)
    let ready: AttachmentLoader.Loaded
    do {
      ready = try await prepared(item, continued: continued)
    } catch is CancellationError {
      giveBack(reply, caption: caption ?? "")
      return
    } catch {
      giveBack(reply, caption: caption ?? "")
      errorMessage = Self.refusalMessage([MediaPreparer.refusal(for: error)])
      return
    }
    let isSent = await upload(
      attachment: ready.kind, fileURL: ready.fileURL, mimeType: ready.mimeType, size: ready.size,
      caption: caption, replyTo: Self.eventId(of: reply), batchId: batchId, continued: continued)
    if !isSent { giveBack(reply, caption: caption ?? "") }
    if ready.fileURL != fileURL { AttachmentLoader.remove(ready) }
  }

  func prepared(
    _ item: AttachmentLoader.Loaded, quality: MediaQuality = .optimised,
    continued: (any ContinuedSend)? = nil
  ) async throws -> AttachmentLoader.Loaded {
    uploadCount += 1
    defer { uploadCount -= 1 }
    let ready: MediaPreparer.Prepared
    do {
      ready = try await cancellablePreparation(of: item, quality: quality, continued: continued)
    } catch {
      continued?.abandon()
      throw error
    }
    guard ready.isCopy else { return item }
    return AttachmentLoader.Loaded(
      id: item.id, kind: ready.kind, fileURL: ready.fileURL, mimeType: ready.mimeType,
      size: ready.size)
  }

  static func refusalMessage(_ refusals: [MediaPreparer.Refusal]) -> String {
    if refusals.contains(.noSpace) {
      return localized("Not sent: there is not enough free space on this device.")
    }
    if refusals.allSatisfy({ $0 == .unsupported }) {
      return localized("Not sent: this format cannot be sent without its location.")
    }
    let count = refusals.count
    return count == 1
      ? localized("This file was not sent: its location could not be removed.")
      : localized("\(count) files were not sent: their location could not be removed.")
  }

  @discardableResult
  func upload(
    attachment kind: OutgoingAttachment.Kind, fileURL: URL, mimeType: String?, size: Int?,
    caption: String? = nil, replyTo: String? = nil, batchId: String? = nil,
    continued: (any ContinuedSend)? = nil, span: ClosedRange<Double> = 0...1
  ) async -> Bool {
    if await refusesGif(mimeType: mimeType, fileURL: fileURL) {
      continued?.abandon()
      return false
    }
    errorMessage = nil
    await SendTurns.pass(roomId)
    uploadCount += 1
    returnToLiveForSend()
    sendCount += 1
    let upload = UUID()
    currentUpload = upload
    uploadSpan = span
    uploadProgress = span.lowerBound > 0 ? span.lowerBound : nil
    defer {
      uploadCount -= 1
      if currentUpload == upload {
        currentUpload = nil
        uploadProgress = span.upperBound < 1 ? span.upperBound : nil
      }
    }
    await timelineToOpen()
    let follow: UploadProgress = { @Sendable [weak self] fraction in
      Task { @MainActor [weak self] in
        self?.report(upload, didReach: fraction, to: continued)
      }
    }
    do {
      try await repository.sendAttachment(
        OutgoingAttachment(
          kind: kind, fileURL: fileURL, mimeType: mimeType, size: size, caption: caption,
          replyTo: replyTo, batchId: batchId),
        progress: follow,
        uploaded: continued.map { send -> UploadProgress in
          { @Sendable fraction in Task { @MainActor in send.uploaded(fraction) } }
        })
      return true
    } catch {
      continued?.abandon()
      errorMessage = Self.attachmentFailureMessage(error)
      return false
    }
  }

  var outgoingDirectory: URL { media.outgoingDirectory }

  private func report(
    _ upload: UUID, didReach fraction: Double, to continued: (any ContinuedSend)?
  ) {
    continued?.uploaded(fraction)
    guard currentUpload == upload else { return }
    let overall = uploadSpan.lowerBound + fraction * (uploadSpan.upperBound - uploadSpan.lowerBound)
    uploadProgress = max(uploadProgress ?? 0, overall)
  }

  static var notEncryptedRefusal: String {
    localized(
      "This chat is not encrypted yet, so nothing was sent. Turn on encryption in the chat info, or leave the chat."
    )
  }

  static func sendFailure(_ error: TimelineError, else message: String) -> String {
    error == .notEncrypted ? notEncryptedRefusal : message
  }

  /// Why an attachment was not sent, as the composer shows it.
  static func attachmentFailureMessage(_ error: TimelineError) -> String {
    switch error {
    case .tooLarge: localized("This file is larger than the server allows.")
    case .unsupportedType: localized("This type of file cannot be sent.")
    case .network: localized("Could not reach the server. Check your connection and try again.")
    case .forbidden: localized("You are not allowed to send files in this chat.")
    case .uploadFailed: localized("Could not upload the file. Please try again.")
    case .notEncrypted: notEncryptedRefusal
    case .notSignedIn, .roomNotFound, .unavailable, .requestFailed:
      localized("Could not send the attachment. Please try again.")
    }
  }

  /// Sends what the preview kept, one after another (pictures sent together show as an album), the caption with the
  /// last one, as the Flutter upload manager does. The composer's draft, which the preview offered as the caption, is
  /// cleared; the copied files are deleted once sent.
  func send(
    batch: [AttachmentLoader.Loaded], caption: String, descriptions: [UUID: String] = [:],
    quality: MediaQuality = .optimised
  ) async {
    beginSend()
    defer { endSend() }
    let caption = caption.trimmingCharacters(in: .whitespacesAndNewlines)
    let reply = takeReply()
    draft = ""
    var continued: [UUID: any ContinuedSend] = [:]
    for item in batch { continued[item.id] = continuedSend(of: item) }
    let limit = await media.maxUploadSize()
    var ready: [AttachmentLoader.Loaded] = []
    var refused: [MediaPreparer.Refusal] = []
    for item in batch {
      do {
        let one = try await prepared(item, quality: quality, continued: continued[item.id])
        if one.fileURL != item.fileURL { AttachmentLoader.remove(item) }
        ready.append(one)
      } catch is CancellationError {
        for send in continued.values { send.abandon() }
        (batch + ready).forEach(AttachmentLoader.remove)
        giveBack(reply, caption: caption)
        return
      } catch {
        AttachmentLoader.remove(item)
        refused.append(MediaPreparer.refusal(for: error))
      }
    }
    let batch = ready
    let tooLarge = batch.filter { item in limit.map { (item.size ?? 0) > $0 } ?? false }
    for item in tooLarge {
      continued[item.id]?.abandon()
      AttachmentLoader.remove(item)
    }
    let kept = batch.filter { item in !tooLarge.contains { $0.id == item.id } }
    var limitMessage: String?
    if let limit, !tooLarge.isEmpty {
      let size = Self.sizeText(limit) ?? localized("\(limit) bytes")
      limitMessage =
        tooLarge.count == 1
        ? localized("This file is larger than the server allows (\(size)).")
        : localized("\(tooLarge.count) files are larger than the server allows (\(size)).")
    }
    let batchId = Self.albumId(for: kept)
    var sent = 0
    for (index, item) in kept.enumerated() {
      let isLast = index == kept.count - 1
      let span = Double(index) / Double(kept.count)...Double(index + 1) / Double(kept.count)
      let isSent = await upload(
        attachment: item.kind, fileURL: item.fileURL, mimeType: item.mimeType, size: item.size,
        caption: Self.caption(
          of: item, descriptions: descriptions, batchCaption: isLast ? caption : ""),
        replyTo: index == 0 ? Self.eventId(of: reply) : nil,
        batchId: item.isVisual ? batchId : nil, continued: continued[item.id], span: span)
      if isSent { sent += 1 }
      AttachmentLoader.remove(item)
    }
    if currentUpload == nil { uploadProgress = nil }
    if sent == 0 { giveBack(reply, caption: caption) }
    if let limitMessage { errorMessage = limitMessage }
    if !refused.isEmpty { errorMessage = Self.refusalMessage(refused) }
  }

  static func albumId(for batch: [AttachmentLoader.Loaded], make: () -> UUID = UUID.init)
    -> String?
  {
    batch.filter(\.isVisual).count >= 2 ? make().uuidString.lowercased() : nil
  }

  static func caption(
    of item: AttachmentLoader.Loaded, descriptions: [UUID: String], batchCaption: String
  ) -> String? {
    if !batchCaption.isEmpty { return batchCaption }
    let description = descriptions[item.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return description.isEmpty ? nil : description
  }

  public var canSend: Bool {
    !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || removesCaption
  }

  private var removesCaption: Bool {
    guard case .editCaption(_, let message) = composerMode else { return false }
    return message.body.mediaCaption != nil
  }

  /// The text after "@" at the end of the draft, while the user is typing a mention; `nil` otherwise.
  public var mentionQuery: String? {
    guard let at = draft.lastIndex(of: "@") else { return nil }
    if at > draft.startIndex, !draft[draft.index(before: at)].isWhitespace { return nil }
    let query = draft[draft.index(after: at)...]
    guard !query.contains(where: \.isNewline), query.count <= 32 else { return nil }
    // A name can hold spaces; two spaces in a row end the mention.
    guard !query.contains("  ") else { return nil }
    return String(query)
  }

  func updateMentionSuggestions() {
    let suggestions = currentMentionSuggestions()
    if suggestions != mentionSuggestions { mentionSuggestions = suggestions }
  }

  private func currentMentionSuggestions() -> [RoomMember] {
    guard let query = mentionQuery?.lowercased() else { return [] }
    let directory = memberDirectory ?? MemberDirectory(members)
    memberDirectory = directory
    let found = directory.suggestions(query, limit: 6)
    guard canNotifyRoom else { return found }
    if RoomMember.offersEveryoneFirst(for: query) { return [.everyone] + found.prefix(5) }
    return query.isEmpty ? Array(found.prefix(5)) + [.everyone] : found
  }

  /// Loads the members for the @ suggestions, once, when the user starts a mention.
  public func loadMembersIfNeeded() async {
    guard mentionQuery != nil, !didLoadMembers, detailsRepository != nil else { return }
    didLoadMembers = true
    await reloadAllMembers()
  }

  private func reloadAllMembers() async {
    guard let detailsRepository else { return }
    let load = memberLoads.start()
    guard let loaded = try? await detailsRepository.members(roomId: roomId) else { return }
    hasAllMembers = true
    if memberLoads.accepts(load) { members = loaded }
  }

  public func followMemberChanges(settle: Duration = .milliseconds(300)) async {
    guard let detailsRepository else { return }
    let changes = await detailsRepository.changes(roomId: roomId)
    if didLoadMembers { await reloadLiveMembers() }
    let reload = Debounce(settle: settle, clock: reloadClock)
    for await change in changes where change == .members {
      guard didLoadMembers || !members.isEmpty else { continue }
      reload { [weak self] in await self?.reloadLiveMembers() }
    }
    await reload.finish()
  }

  private func reloadLiveMembers() async {
    guard hasAllMembers else { return await reloadAllMembers() }
    guard let detailsRepository else { return }
    let load = memberLoads.start()
    guard let loaded = try? await detailsRepository.membersNoSync(roomId: roomId),
      memberLoads.accepts(load)
    else { return }
    members = loaded
  }

  /// Replaces the "@query" at the end of the draft with "@Name " and remembers the person.
  public func pickMention(_ member: RoomMember) {
    guard let at = draft.lastIndex(of: "@") else { return }
    let name = Self.mentionName(member)
    draft = String(draft[..<at]) + "@" + name + " "
    // « @room » stays as text: the data layer reads it there, it is no link to a person.
    if member != .everyone, !mentions.contains(member) { mentions.append(member) }
  }

  /// The name a mention shows, without the characters Markdown links use.
  static func mentionName(_ member: RoomMember) -> String {
    member.name.filter { !"[]()".contains($0) }
  }

  /// Turns each picked "@Name" of `text` into a Markdown link to the person, which the data layer sends as a mention.
  static func applyingMentions(_ mentions: [RoomMember], to text: String) -> String {
    var result = text
    for member in mentions {
      let name = mentionName(member)
      result = result.replacingOccurrences(
        of: "@" + name, with: "[\(name)](https://matrix.to/#/\(member.id))")
    }
    return result
  }

  /// Sends the draft as a new message, a reply or an edit; the draft is cleared at once and put back if sending fails.
  public func send() async {
    let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !isPreparingText else { return }
    guard !typed.isEmpty else {
      if removesCaption { isConfirmingCaptionRemoval = true }
      return
    }
    let line = SendTurns.textLine(roomId)
    let waits = typed.utf16.count > MessageSplitter.maxUnits || SendTurns.isBusy(line)
    beginSend()
    defer { endSend() }
    let mode = composerMode
    // A new message that starts with « / » is a bot's command, a client command (`/me`, `/shrug`), or a mistake
    // that is not sent, as on the web.
    var prepared = ComposerCommand.message(typed)
    if case .new = mode, BotCommand.command(for: typed, in: botCommands) == nil {
      prepared = ComposerCommand.prepare(typed)
    }
    if case .unknown = prepared {
      errorMessage =
        localized(
          "This command does not exist. Start with “//” to send a text that starts with “/”.")
      return
    }
    let splitter = messageSplitter
    var parts: [MessageSplitter.Part] = []
    switch mode {
    case .edit, .editCaption:
      guard splitter.fits(typed, maxBytes: MessageSplitter.maxEditBytes) else {
        if case .editCaption = mode {
          errorMessage = localized("This caption is too long. Shorten it.")
        } else {
          errorMessage = localized("This edit is too long. Shorten it or send it as a new message.")
        }
        return
      }
    case .reply:
      guard let pieces = await split(typed) else { return }
      parts = pieces
    case .new:
      if case .message(let body) = prepared, !typed.hasPrefix("/") || typed.hasPrefix("//"),
        BotCommand.command(for: typed, in: botCommands) == nil
      {
        guard let pieces = await split(body) else { return }
        parts = pieces
      } else if !splitter.fits(typed) {
        errorMessage = localized("This command is too long. Shorten it.")
        return
      }
    }
    let picked = mentions
    mentions = []
    if !mode.isEdit { returnToLiveForSend() }
    sendCount += 1
    draft = ""
    let place = SendTurns.reserve(line)
    if parts.count > 1 {
      composerMode = .new
      errorMessage = nil
      await SendTurns.wait(for: place)
      await send(parts: parts, typed: typed, mentions: picked, mode: mode)
      SendTurns.release(line)
      restoreHeldDraft()
      await notices().stop()
      return
    }
    await SendTurns.wait(for: place)
    defer { SendTurns.release(line) }
    await notices().stop()
    composerMode = .new
    errorMessage = nil
    do {
      switch mode {
      case .new:
        if let command = BotCommand.command(for: typed, in: botCommands) {
          try await repository.send(command: command, text: typed)
        } else if case .emote(let action) = prepared {
          try await repository.send(emote: Self.applyingMentions(picked, to: action))
        } else if case .message(let body) = prepared {
          try await repository.send(text: Self.applyingMentions(picked, to: body))
        }
      case .reply(let eventId, _):
        try await repository.reply(text: Self.applyingMentions(picked, to: typed), to: eventId)
      case .edit(let eventId, let isEmote):
        let text = Self.applyingMentions(picked, to: typed)
        try await repository.edit(eventId: eventId, content: isEmote ? .emote(text) : .text(text))
      case .editCaption(let eventId, _):
        try await repository.edit(
          eventId: eventId, content: .caption(Self.applyingMentions(picked, to: typed)))
      }
      restoreHeldDraft()
    } catch {
      let isEditingAnother = waits && isEditing
      if !waits {
        draft = typed
      } else if mode.isEdit, !isEditing {
        heldDraft = Self.joined(heldDraft, draft)
        draft = typed
      } else {
        giveBack(unsent: typed)
      }
      mentions = picked
      if !isEditingAnother { composerMode = mode }
      errorMessage = Self.sendFailure(error, else: Self.messageFailure(error))
      if waits { await repository.saveDraft(draftToKeep()) }
    }
  }

  /// Writes the format's Markdown around the selected part of the draft, or takes it off; returns what to select
  /// after.
  func format(_ format: TextFormat, selection: Range<String.Index>) -> Range<String.Index> {
    let result = TextFormatting.apply(format, to: draft, selection: offsets(of: selection))
    draft = result.text
    return indices(of: result.selection)
  }

  /// The link the « Add a link » dialog starts from: the one the selection is in, or the selected text.
  func linkTarget(selection: Range<String.Index>) -> LinkTarget {
    TextFormatting.linkTarget(in: draft, selection: offsets(of: selection))
  }

  /// Writes the link over its target and returns the caret after it; `nil`, and the draft unchanged, when `url` is not
  /// a web address.
  func addLink(_ target: LinkTarget, label: String, url: String) -> Range<String.Index>? {
    guard let address = TextFormatting.webAddress(url) else { return nil }
    let result = TextFormatting.link(target, in: draft, label: label, url: address)
    draft = result.text
    return indices(of: result.selection)
  }

  private func offsets(of range: Range<String.Index>) -> Range<Int> {
    let range = range.clamped(to: draft.startIndex..<draft.endIndex)
    let start = draft.distance(from: draft.startIndex, to: range.lowerBound)
    return start..<(start + draft.distance(from: range.lowerBound, to: range.upperBound))
  }

  private func indices(of range: Range<Int>) -> Range<String.Index> {
    let start = draft.index(draft.startIndex, offsetBy: range.lowerBound)
    return start..<draft.index(start, offsetBy: range.count)
  }

  public func reply(to message: TimelineMessage) {
    guard let eventId = message.eventId else { return }
    if isEditing { cancelComposerMode() }
    composerMode = .reply(
      eventId: eventId, to: .init(senderName: message.senderName, text: message.readableText)
    )
  }

  public func edit(_ message: TimelineMessage) {
    guard message.isOwn, message.meeting == nil, let eventId = message.eventId else { return }
    switch message.body {
    case .text(let text): startEditing(.edit(eventId: eventId), text: text)
    case .emote(let text): startEditing(.edit(eventId: eventId, isEmote: true), text: text)
    default: return
    }
  }

  private func startEditing(_ mode: ComposerMode, text: String) {
    if !isEditing {
      heldDraft = Self.joined(heldDraft, draft)
      heldMentions += mentions.filter { !heldMentions.contains($0) }
    }
    mentions = []
    composerMode = mode
    draft = text
  }

  public func cancelComposerMode() {
    if isEditing {
      draft = ""
      mentions = []
    }
    composerMode = .new
    restoreHeldDraft()
  }
}

extension RoomViewModel {
  static func isCaptionable(_ message: TimelineMessage) -> Bool {
    switch message.body {
    case .image, .video, .file: true
    case .audio: message.voice == nil
    default: false
    }
  }

  static func shownCaption(of message: TimelineMessage) -> String? {
    guard let caption = message.body.mediaCaption else { return nil }
    guard let formatted = message.formatted, formatted.hasSpoiler else { return caption }
    return MessageBody.spoken(formatted)
  }

  static func caption(in media: [TimelineMessage]) -> String? {
    media.filter(isCaptionable).compactMap(shownCaption).last
  }

  static func hasSpoiler(_ message: TimelineMessage) -> Bool {
    message.formatted?.hasSpoiler == true
  }

  func mayEditCaption(_ message: TimelineMessage) -> Bool {
    message.isOwn && message.eventId != nil && message.batchId == nil
      && Self.isCaptionable(message) && !isArchived && !isComposerReplaced
  }

  public func editCaption(_ message: TimelineMessage) {
    guard mayEditCaption(message), !Self.hasSpoiler(message), let eventId = message.eventId else {
      return
    }
    startEditing(
      .editCaption(eventId: eventId, message: message), text: message.body.mediaCaption ?? "")
  }

  public func removeCaption(_ message: TimelineMessage) async {
    guard mayEditCaption(message), let eventId = message.eventId else { return }
    errorMessage = nil
    do {
      try await repository.edit(eventId: eventId, content: .caption(nil))
      if case .editCaption(eventId, _) = composerMode { cancelComposerMode() }
    } catch {
      errorMessage = Self.sendFailure(error, else: Self.messageFailure(error))
    }
  }

  func confirmCaptionRemoval() async {
    guard case .editCaption(_, let message) = composerMode else { return }
    await removeCaption(message)
  }
}
