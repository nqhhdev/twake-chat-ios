import Domain
import Foundation
import SwiftUI

/// A message's menu and selection: react, copy, share, forward, save, report, block and delete.
extension RoomViewModel {
  /// The versions of an edited message, the original first; `nil` in an encrypted chat.
  func editHistory(of message: TimelineMessage) async -> [MessageVersion]? {
    guard let eventId = message.eventId else { return [] }
    return await repository.editHistory(of: eventId)
  }

  public var canSave: Bool { saved != nil }

  func loadSaved() async {
    guard let saved else { return }
    savedEventIds = Set(await saved.savedRefs().filter { $0.roomId == roomId }.map(\.eventId))
  }

  public func isSaved(_ message: TimelineMessage) -> Bool {
    message.eventId.map(savedEventIds.contains) ?? false
  }

  /// Saves the message to Saved messages, or forgets it.
  public func toggleSaved(_ message: TimelineMessage) async {
    guard let saved, let eventId = message.eventId else { return }
    let save = !savedEventIds.contains(eventId)
    do {
      try await saved.setSaved(save, roomId: roomId, eventId: eventId)
      if save { savedEventIds.insert(eventId) } else { savedEventIds.remove(eventId) }
      showToast(save ? localized("Saved") : localized("Removed from saved messages"))
    } catch {
      errorMessage = localized("Could not update your saved messages.")
    }
  }

  static func reactionBar(recents: [String]) -> [String] {
    var bar: [String] = []
    for key in recents + quickReactions where !bar.contains(key) && !key.isEmpty {
      bar.append(key)
      if bar.count == quickReactions.count { break }
    }
    return bar
  }

  func loadRecentReactions() async {
    reactionBar = Self.reactionBar(recents: await repository.recentReactions())
  }

  /// Sends again the message that failed to send.
  public func retry(_ message: TimelineMessage) async {
    guard message.sendState == .failed(isRecoverable: false) || message.explainedFailure != nil,
      let transactionId = message.transactionId
    else { return }
    await repository.retrySend(transactionId: transactionId)
    showToast(localized("Sending again"))
  }

  /// Shows who sent a reaction.
  func showReactors(_ reaction: TimelineMessage.Reaction) {
    peopleSheet = PeopleSheet(
      title: localized("Reacted \(reaction.key)"), userIds: reaction.senderIds)
  }

  /// The room's members, for names and pictures in the people sheets.
  func roomMembers() async -> [RoomMember] {
    if members.isEmpty, let detailsRepository {
      members = (try? await detailsRepository.members(roomId: roomId)) ?? []
    }
    return members
  }

  /// Shows who has seen a message.
  func showReaders(of message: TimelineMessage) {
    peopleSheet = PeopleSheet(title: localized("Seen by"), userIds: message.readerIds)
  }

  public func startSelecting(_ message: TimelineMessage) {
    guard let eventId = message.eventId else { return }
    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
      composerMode = .new
      selectedMessages = [eventId: message]
      isSelectingMessages = true
    }
  }

  public func toggleSelection(_ message: TimelineMessage) {
    guard let eventId = message.eventId else { return }
    if selectedMessages.removeValue(forKey: eventId) == nil { selectedMessages[eventId] = message }
  }

  public func isSelected(_ message: TimelineMessage) -> Bool {
    message.eventId.map { selectedMessages[$0] != nil } ?? false
  }

  public func endSelecting() {
    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
      isSelectingMessages = false
      selectedMessages = [:]
    }
  }

  /// The picked messages, oldest first.
  public var orderedSelection: [TimelineMessage] {
    selectedMessages.values.sorted { $0.date < $1.date }
  }

  /// Every picked message may be deleted by the user.
  public var canDeleteSelection: Bool {
    !selectedMessages.isEmpty && selectedMessages.values.allSatisfy(canDelete)
  }

  /// The text of the picked messages, oldest first, each with its sender, as Telegram copies several messages.
  public var selectionText: String {
    orderedSelection.compactMap { message in
      Self.text(of: message.body).map { "\(message.senderName): \($0)" }
    }.joined(separator: "\n")
  }

  public func copySelection() {
    UIPasteboard.general.string = selectionText
    showToast(
      selectedMessages.count == 1
        ? localized("Copied") : localized("Copied \(selectedMessages.count) messages"))
    endSelecting()
  }

  public func deleteSelection() async {
    guard canDeleteSelection else { return }
    let messages = orderedSelection
    endSelecting()
    for message in messages { await delete(message) }
  }

  /// Forwards several messages to one room, oldest first.
  public func forward(_ messages: [TimelineMessage], to room: RoomSummary) async {
    let (messages, refusal, refused) = await withoutRefusedGifs(messages, to: room)
    var failures: [TimelineError] = []
    for message in messages {
      guard let eventId = message.eventId else { continue }
      do { try await repository.forward(eventId: eventId, to: room.id) } catch {
        failures.append(error)
      }
    }
    endSelecting()
    var reports: [String] = []
    if let refusal {
      reports.append(Self.gifsForwardRefusal(refusal, count: refused, room: room))
    }
    if let failure = failures.last {
      reports.append(
        Self.sendFailure(
          failure, else: localized("\(failures.count) messages could not be forwarded.")))
    }
    if reports.isEmpty {
      showToast(localized("Forwarded to \(room.name)"))
    } else {
      errorMessage = reports.joined(separator: " ")
    }
  }

  public func forward(_ message: TimelineMessage, to room: RoomSummary) async {
    guard let eventId = message.eventId else { return }
    let (_, refusal, refused) = await withoutRefusedGifs([message], to: room)
    if let refusal {
      errorMessage = Self.gifsForwardRefusal(refusal, count: refused, room: room)
      return
    }
    do {
      try await repository.forward(eventId: eventId, to: room.id)
      showToast(localized("Forwarded to \(room.name)"))
    } catch {
      errorMessage = Self.sendFailure(error, else: localized("Could not forward the message."))
    }
  }

  /// Reports a message to the server's moderators.
  public func report(_ message: TimelineMessage, reason: String) async {
    guard let eventId = message.eventId else { return }
    let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
    do {
      try await repository.report(eventId: eventId, reason: reason.isEmpty ? nil : reason)
      showToast(localized("Reported"))
    } catch {
      errorMessage = localized("Could not report the message. Please try again.")
    }
  }

  /// Blocks the message's sender: nothing from them shows any more, in any room.
  public func block(_ message: TimelineMessage) async {
    do {
      try await repository.ignore(userId: message.senderId)
      images.removeAll()
      showToast(localized("Blocked \(message.senderName)"))
      if message.senderId == directUserId {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
          blockedUserId = message.senderId
        }
      }
    } catch {
      errorMessage = localized("Could not block \(message.senderName). Please try again.")
    }
  }

  /// The user may delete this message: their own, or anyone's as a moderator. Their own message that is not sent
  /// yet (still sending, or failed) is discarded instead, so it never leaves the device.
  public func canDelete(_ message: TimelineMessage) -> Bool {
    if message.eventId == nil { return message.isOwn && message.transactionId != nil }
    guard message.body != .redacted else { return false }
    return message.isOwn || canRedactOthers
  }

  /// The `matrix.to` link to the message, to share it outside the app; `nil` before it is sent.
  public func link(to message: TimelineMessage) -> URL? {
    guard let eventId = message.eventId else { return nil }
    let via = MatrixLink.server(of: message.senderId).map { [$0] } ?? []
    return MatrixLink.room(idOrAlias: roomId, eventId: eventId, via: via).url
  }

  /// Copies the message's link and confirms it.
  public func copyLink(to message: TimelineMessage) {
    guard let url = link(to: message) else { return }
    UIPasteboard.general.url = url
    showToast(localized("Link copied"))
  }

  public func delete(_ message: TimelineMessage) async {
    guard canDelete(message) else { return }
    do {
      if let eventId = message.eventId {
        try await repository.redact(eventId: eventId)
      } else if let transactionId = message.transactionId {
        try await repository.discardUnsent(transactionId: transactionId)
      }
    } catch {
      errorMessage = localized("Could not delete the message.")
    }
  }

  /// One reaction per person, as the Flutter and web clients keep it: a new emoji replaces the user's own earlier
  /// one, and tapping the own emoji removes it. The new reaction is sent before the old one is removed, so the row of
  /// reactions is never empty in between. What other people sent, from any client, is left as it is.
  public func toggleReaction(_ key: String, on message: TimelineMessage) async {
    guard let eventId = message.eventId else { return }
    let adds = !message.reactions.contains { $0.key == key && $0.includesOwn }
    let replaced =
      adds ? message.reactions.filter { $0.includesOwn && $0.key != key }.map(\.key) : []
    do {
      try await repository.toggleReaction(key, on: eventId)
      for old in replaced { try await repository.toggleReaction(old, on: eventId) }
      if adds {
        reactionBar = Self.reactionBar(recents: [key] + reactionBar)
        await repository.addRecentReaction(key)
      }
    } catch {
      errorMessage = Self.sendFailure(error, else: localized("Could not send the reaction."))
    }
  }

  func releaseDownloaded(_ media: DownloadedMedia) {
    media.discard()
  }

  public func file(of message: TimelineMessage) async -> DownloadedMedia? {
    guard let reference = message.media, !Task.isCancelled else { return nil }
    do {
      let file = try await media.file(reference, filename: Self.fileName(of: message))
      if Task.isCancelled { return nil }
      return file
    } catch {
      if Task.isCancelled { return nil }
      errorMessage = localized("Could not download the file.")
      return nil
    }
  }

  static let simultaneousDownloads = 2

  func files(of messages: [TimelineMessage]) async -> [DownloadedMedia?] {
    await withTaskGroup(of: (Int, DownloadedMedia?).self) { group in
      var next = 0
      let start = min(Self.simultaneousDownloads, messages.count)
      for _ in 0..<start {
        let index = next
        let message = messages[index]
        next += 1
        group.addTask { (index, await self.file(of: message)) }
      }
      var files = [DownloadedMedia?](repeating: nil, count: messages.count)
      for await (index, file) in group {
        files[index] = file
        if next < messages.count {
          let index = next
          let message = messages[index]
          next += 1
          group.addTask { (index, await self.file(of: message)) }
        }
      }
      return files
    }
  }

  func share(_ messages: [TimelineMessage]) async {
    guard !messages.isEmpty, !isPreparingShare else { return }
    isPreparingShare = true
    defer { isPreparingShare = false }
    let found = await files(of: messages)
    let files = found.compactMap { $0 }
    if files.count == messages.count {
      sharedFiles = DownloadedFiles(files: files)
    } else {
      for file in files { releaseDownloaded(file) }
    }
  }

  func closeShare() {
    let files = sharedFiles
    sharedFiles = nil
    if let files {
      for file in files.files { releaseDownloaded(file) }
    }
  }

  /// The name a message's file is saved under.
  public static func fileName(of message: TimelineMessage) -> String {
    switch message.body {
    case .file(let name): name
    case .image: "image"
    case .video: "video"
    case .audio: "audio"
    default: "file"
    }
  }

  /// "1.2 MB" for a file's size, as the Flutter file bubble shows it.
  public static func sizeText(_ bytes: Int?) -> String? {
    bytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
  }

  public static func text(of body: TimelineMessage.Body) -> String? {
    body.plainText
  }
}

extension RoomViewModel {
  enum GifForwardRefusal {
    case off
    case unknown
  }

  func withoutRefusedGifs(_ messages: [TimelineMessage], to room: RoomSummary) async -> (
    kept: [TimelineMessage], refusal: GifForwardRefusal?, refused: Int
  ) {
    let gifs = messages.filter(Self.isGif)
    guard !gifs.isEmpty else { return (messages, nil, 0) }
    let enabled = await repository.gifsEnabled(in: room.id)
    guard enabled != true else { return (messages, nil, 0) }
    return (
      messages.filter { !Self.isGif($0) }, enabled == nil ? .unknown : .off, gifs.count
    )
  }

  static func gifsForwardRefusal(_ refusal: GifForwardRefusal, count: Int, room: RoomSummary)
    -> String
  {
    switch refusal {
    case .off:
      localized("\(count) GIFs not forwarded to \(room.name): GIFs are off there.")
    case .unknown:
      localized(
        "\(count) GIFs not forwarded to \(room.name): its settings could not be checked. Please try again."
      )
    }
  }
}
