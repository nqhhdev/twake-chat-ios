import Domain

extension RoomViewModel {
  func presentMessage(_ message: TimelineMessage) -> TimelineMessage {
    guard case .loaded(let items) = state else { return message }
    for case .message(let present) in items.lazy.map(\.kind) {
      if let id = message.eventId {
        if present.eventId == id { return present }
      } else if let id = message.transactionId, present.transactionId == id {
        return present
      }
    }
    return message
  }

  func presentAlbum(_ album: AlbumRowModel?) -> AlbumRowModel? {
    guard let album else { return nil }
    let messages = album.messages.map { presentMessage($0) }.filter { $0.body != .redacted }
    guard !messages.isEmpty else { return nil }
    return AlbumRowModel(
      id: album.id, messages: messages, position: album.position, isRead: album.isRead)
  }

  func presentMedia(of message: TimelineMessage, album: AlbumRowModel?) -> [TimelineMessage] {
    if album != nil { return presentAlbum(album)?.messages ?? [] }
    return [presentMessage(message)].filter { $0.body != .redacted }
  }

  nonisolated static func canForward(_ message: TimelineMessage) -> Bool {
    guard message.eventId != nil else { return false }
    return switch message.body {
    case .redacted, .unableToDecrypt: false
    default: true
    }
  }

  nonisolated static func forwardable(_ media: [TimelineMessage]) -> [TimelineMessage] {
    media.filter { canForward($0) }
  }

  func shareable(_ media: [TimelineMessage]) -> [TimelineMessage] {
    media.filter { mediaAccess(to: $0).isPermitted }
  }

  func actionContext(
    for message: TimelineMessage, media: [TimelineMessage]
  ) -> MessageActionContext {
    var context = MessageActionContext(isSent: message.eventId != nil, isOwn: message.isOwn)
    switch message.body {
    case .text, .emote: context.isEditable = message.meeting == nil
    default: break
    }
    context.canForward = !Self.forwardable(media).isEmpty
    context.hasFailure = message.explainedFailure != nil
    context.hasCaption = Self.caption(in: media) != nil
    context.hasText =
      Self.text(of: message.body) != nil
      && !(Self.isCaptionable(message) && message.body.mediaCaption != nil)
    if media.count <= 1, mayEditCaption(message) {
      context.canAddCaption = message.body.mediaCaption == nil
      context.canRemoveCaption = message.body.mediaCaption != nil
      context.canEditCaption = context.canRemoveCaption && !Self.hasSpoiler(message)
    }
    context.hasSelectableText =
      MessageBody.selectableText(of: message.body, formatted: message.formatted) != nil
    let shared = shareable(media)
    context.hasMedia = shared.contains { $0.media != nil }
    context.canSaveToPhotos = Self.canSaveToPhotos(shared)
    context.canCompose = !isArchived && !isComposerReplaced
    context.canPin = canPin && !isArchived
    context.canOpenThreads = canOpenThreads
    context.canSave = canSave
    context.isSaved = isSaved(message)
    context.isPinned = isPinned(message)
    context.canAssociateMeeting = canAssociateMeeting(message)
    context.hasMeeting = message.meeting != nil && message.body != .redacted
    context.canTranscribe = canTranscribe(message)
    if case .transcribed = transcription(of: message) { context.isTranscribed = true }
    context.canTranslate = canTranslate(message)
    if case .translated = translation(of: message) { context.isTranslated = true }
    context.isEdited = message.isEdited && message.body != .redacted
    context.canEndPoll = canEndPoll(message) && context.canCompose
    context.canDelete = canDelete(message) && !(isArchived && message.eventId != nil)
    return context
  }
}
