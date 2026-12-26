import Domain
import Foundation

extension RoomViewModel {
  static let textFileOfferUnits = 40_000
  private static let hintThresholdUnits = 500

  var messageSplitter: MessageSplitter {
    var mentionCosts: [String: Int] = [:]
    for member in mentions {
      mentionCosts["@" + Self.mentionName(member)] =
        2 * (member.id.utf8.count + member.name.utf8.count) + 120
    }
    var emoteCosts: [String: Int] = [:]
    for emote in emotes {
      emoteCosts[emote.shortcode] = 2 * emote.url.utf8.count + 4 * emote.shortcode.utf8.count + 120
    }
    return MessageSplitter(mentions: mentionCosts, emotes: emoteCosts)
  }

  var offersTextFile: Bool {
    partCount > 1 && draft.utf16.count > Self.textFileOfferUnits
  }

  private var splitsDraft: Bool {
    if isEditing { return false }
    guard composerMode == .new else { return true }
    let typed = draft.drop(while: \.isWhitespace)
    return !typed.hasPrefix("/") || typed.hasPrefix("//")
  }

  func updateSendHint(settle: Duration = .milliseconds(250)) async {
    let text = draft
    guard splitsDraft, text.utf16.count > Self.hintThresholdUnits else {
      partCount = 1
      return
    }
    try? await Task.sleep(for: settle)
    guard !Task.isCancelled else { return }
    let splitter = messageSplitter
    let count = await Task.detached {
      splitter.split(text.trimmingCharacters(in: .whitespacesAndNewlines)).count
    }.value
    guard !Task.isCancelled, draft == text else { return }
    partCount = count
  }

  func split(_ text: String) async -> [MessageSplitter.Part]? {
    let splitter = messageSplitter
    guard text.utf16.count > MessageSplitter.maxUnits else { return splitter.split(text) }
    isPreparingText = true
    defer { isPreparingText = false }
    let before = draft
    let mode = composerMode
    let parts = await Task.detached { splitter.split(text) }.value
    return draft == before && composerMode == mode ? parts : nil
  }

  func send(
    parts: [MessageSplitter.Part], typed: String, mentions picked: [RoomMember],
    mode: ComposerMode
  ) async {
    sendingParts += 1
    defer { sendingParts -= 1 }
    await SendTurns.take(roomId)
    defer { SendTurns.release(roomId) }
    var saved = ""
    for (index, part) in parts.enumerated() {
      var unsent = typed
      if index > 0 {
        unsent = part.remainder.hasPrefix("/") ? "/" + part.remainder : part.remainder
      }
      saved = draftToKeep(with: unsent)
      await repository.saveDraft(saved)
      let text = Self.applyingMentions(picked, to: part.text)
      do {
        if index == 0, case .reply(let eventId, _) = mode {
          try await repository.reply(text: text, to: eventId)
        } else {
          try await repository.send(text: text)
        }
      } catch {
        let wasEditing = isEditing
        giveBack(unsent: unsent)
        mentions = picked + mentions.filter { !picked.contains($0) }
        if index == 0, !wasEditing { composerMode = mode }
        errorMessage = Self.sendFailure(
          error,
          else: index == 0
            ? Self.messageFailure(error)
            : localized("Only part of your message was sent. The rest is still in the composer."))
        break
      }
    }
    let kept = draftToKeep()
    if kept.isEmpty, let current = await repository.loadDraft(), current != saved { return }
    await repository.saveDraft(kept)
  }

  var isEditing: Bool { composerMode.isEdit }

  static func joined(_ first: String, _ second: String) -> String {
    [first, second].filter { !$0.isEmpty }.joined(separator: "\n")
  }

  func draftToKeep(with unsent: String = "") -> String {
    Self.joined(unsent, isEditing ? heldDraft : Self.joined(heldDraft, draft))
  }

  func giveBack(unsent: String) {
    if isEditing {
      heldDraft = Self.joined(unsent, heldDraft)
    } else {
      draft = Self.joined(unsent, draft)
    }
  }

  func restoreHeldDraft() {
    guard !isEditing else { return }
    mentions = heldMentions + mentions.filter { !heldMentions.contains($0) }
    heldMentions = []
    guard !heldDraft.isEmpty else { return }
    draft = Self.joined(heldDraft, draft)
    heldDraft = ""
  }

  func restoreSavedDraft(afterSending: Bool) async {
    await SendTurns.pass(roomId)
    guard !Task.isCancelled, afterSending || draft.isEmpty,
      let saved = await repository.loadDraft(), saved != draftToKeep()
    else { return }
    giveBack(unsent: saved)
  }

  public func offerDraft(_ text: String) async {
    await restoreSavedDraft(afterSending: false)
    guard !text.isEmpty, draftToKeep() != text else { return }
    if draftToKeep().isEmpty, !isEditing {
      draft = text
    } else {
      offeredDraft = text
    }
  }

  public func replaceDraft(with text: String) {
    offeredDraft = nil
    if isEditing {
      heldMentions = []
      heldDraft = text
    } else {
      mentions = []
      draft = text
    }
  }

  public func discardOfferedDraft() {
    offeredDraft = nil
  }

  static func messageFailure(_ error: TimelineError) -> String {
    error == .tooLarge
      ? localized("Too long to send")
      : localized("Could not send your message. Please try again.")
  }

  func sendDraftAsTextFile() async {
    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !isEditing, !text.isEmpty else { return }
    beginSend()
    defer { endSend() }
    let data = Data(text.utf8)
    guard let folder = try? OutgoingFiles.newFolder(in: outgoingDirectory) else {
      errorMessage = localized("Could not send the attachment. Please try again.")
      return
    }
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "message.txt")
    guard
      (try? data.write(to: file, options: .completeFileProtectionUntilFirstUserAuthentication))
        != nil
    else {
      errorMessage = localized("Could not send the attachment. Please try again.")
      return
    }
    let reply = takeReply()
    let typed = draft
    let picked = mentions
    draft = ""
    let isSent = await upload(
      attachment: .file, fileURL: file, mimeType: "text/plain", size: data.count,
      replyTo: Self.eventId(of: reply))
    guard !isSent else { return }
    giveBack(unsent: typed)
    mentions = picked + mentions.filter { !picked.contains($0) }
    if let reply, composerMode == .new { composerMode = reply }
  }
}
