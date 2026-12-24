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

  func actionContext(
    for message: TimelineMessage, media: [TimelineMessage]
  ) -> MessageActionContext {
    var context = MessageActionContext(isSent: message.eventId != nil, isOwn: message.isOwn)
    if case .text = message.body { context.isText = true }
    switch message.body {
    case .redacted, .unableToDecrypt: context.canForward = false
    default: context.canForward = true
    }
    context.hasFailure = message.explainedFailure != nil
    context.hasText = Self.text(of: message.body) != nil
    context.hasSelectableText =
      MessageBody.selectableText(of: message.body, formatted: message.formatted) != nil
    context.hasMedia = media.contains { $0.media != nil }
    context.canSaveToPhotos = Self.canSaveToPhotos(media)
    context.canCompose = !isArchived && !isComposerReplaced
    context.canPin = canPin && !isArchived
    context.canOpenThreads = canOpenThreads
    context.canSave = canSave
    context.isSaved = isSaved(message)
    context.isPinned = isPinned(message)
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
