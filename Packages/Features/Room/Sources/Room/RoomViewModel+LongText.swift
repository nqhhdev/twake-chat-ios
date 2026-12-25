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
    if case .edit = composerMode { return false }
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

  func send(
    parts: [MessageSplitter.Part], typed: String, mentions picked: [RoomMember],
    mode: ComposerMode
  ) async {
    beginSend()
    sendingParts += 1
    defer {
      sendingParts -= 1
      endSend()
    }
    for (index, part) in parts.enumerated() {
      var unsent = typed
      if index > 0 {
        unsent = part.remainder.hasPrefix("/") ? "/" + part.remainder : part.remainder
      }
      await repository.saveDraft(joinedWithDraft(unsent))
      let text = Self.applyingMentions(picked, to: part.text)
      do {
        if index == 0, case .reply(let eventId, _) = mode {
          try await repository.reply(text: text, to: eventId)
        } else {
          try await repository.send(text: text)
        }
      } catch {
        draft = joinedWithDraft(unsent)
        mentions = picked + mentions.filter { !picked.contains($0) }
        if index == 0 { composerMode = mode }
        errorMessage = Self.sendFailure(
          error,
          else: index == 0
            ? Self.messageFailure(error)
            : localized("Only part of your message was sent. The rest is still in the composer."))
        break
      }
    }
    if case .edit = composerMode { return }
    await repository.saveDraft(draft)
  }

  private func joinedWithDraft(_ unsent: String) -> String {
    if case .edit = composerMode { return unsent }
    return draft.isEmpty ? unsent : unsent + "\n" + draft
  }

  static func messageFailure(_ error: TimelineError) -> String {
    error == .tooLarge
      ? localized("Too long to send")
      : localized("Could not send your message. Please try again.")
  }

  func sendDraftAsTextFile() async {
    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    if case .edit = composerMode { return }
    guard !text.isEmpty else { return }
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
    draft = joinedWithDraft(typed)
    mentions = picked + mentions.filter { !picked.contains($0) }
    if let reply, composerMode == .new { composerMode = reply }
  }
}
