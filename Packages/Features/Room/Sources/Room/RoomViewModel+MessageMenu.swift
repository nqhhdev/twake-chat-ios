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

  var showsComposer: Bool {
    !isArchived && successorLink == nil && canSendMessages && blockedUserId == nil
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
    context.hasMedia = message.media != nil
    context.canSaveToPhotos = Self.canSaveToPhotos(media)
    context.canCompose = showsComposer
    context.canPin = !isArchived
    context.canOpenThreads = canOpenThreads
    context.canSave = canSave
    context.isSaved = isSaved(message)
    context.isPinned = isPinned(message)
    context.canTranscribe = canTranscribe(message)
    if case .transcribed = transcription(of: message) { context.isTranscribed = true }
    context.canTranslate = canTranslate(message)
    if case .translated = translation(of: message) { context.isTranslated = true }
    context.isEdited = message.isEdited && message.body != .redacted
    context.canEndPoll = canEndPoll(message) && showsComposer
    context.canDelete = canDelete(message) && !(isArchived && message.eventId != nil)
    return context
  }
}
