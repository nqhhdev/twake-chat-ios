import Testing

@testable import Room

struct MessageActionPagesTests {
  private func ownText() -> MessageActionContext {
    MessageActionContext(
      isSent: true, isOwn: true, isText: true, hasText: true, hasSelectableText: true,
      canOpenThreads: true, canSave: true, canTranslate: true, canDelete: true)
  }

  @Test func anOwnTextMessageOpensOnReplyForwardCopyInfoAndSave() {
    let pages = MessageActionPages.make(ownText())
    #expect(
      pages[0] == [.reply, .forward, .copy, .info, .save, .delete, .more])
    #expect(pages[1].contains(.edit))
    #expect(pages[1].contains(.replyInThread))
    #expect(pages.allSatisfy { $0.filter { $0 != .delete && $0 != .more }.count <= 5 })
    #expect(pages.allSatisfy { $0.contains(.delete) && $0.last == .more })
  }

  @Test func aReceivedTextMessageHasNoEditAndKeepsReport() {
    var context = ownText()
    context.isOwn = false
    context.canDelete = false
    let pages = MessageActionPages.make(context)
    let kinds = pages.flatMap { $0 }
    #expect(!kinds.contains(.edit))
    #expect(!kinds.contains(.seenBy))
    #expect(kinds.contains(.report))
    #expect(kinds.contains(.block))
    #expect(pages[0] == [.reply, .forward, .copy, .info, .save, .more])
  }

  @Test func aMediaMessageWithoutTextPacksTheNextActionsForward() {
    let pages = MessageActionPages.make(
      MessageActionContext(
        isSent: true, hasMedia: true, canSaveToPhotos: true, canOpenThreads: true, canSave: true))
    #expect(pages[0] == [.reply, .forward, .info, .save, .pin, .more])
    #expect(pages.flatMap { $0 }.contains(.share))
    #expect(pages.flatMap { $0 }.contains(.saveToPhotos))
  }

  @Test func aVoiceMessageOffersTranscription() {
    let kinds = MessageActionPages.make(
      MessageActionContext(isSent: true, canTranscribe: true)
    ).flatMap { $0 }
    #expect(kinds.contains(.transcribe))
    let hidden = MessageActionPages.make(
      MessageActionContext(isSent: true, isTranscribed: true)
    ).flatMap { $0 }
    #expect(hidden.contains(.hideTranscription))
    #expect(!hidden.contains(.transcribe))
  }

  @Test func aPollOffersEndPoll() {
    let kinds = MessageActionPages.make(
      MessageActionContext(isSent: true, canEndPoll: true, canDelete: true)
    ).flatMap { $0 }
    #expect(kinds.contains(.endPoll))
    #expect(kinds.contains(.delete))
  }

  @Test func anUnsentMessageIsOnlyCopySelectTextAndDelete() {
    let pages = MessageActionPages.make(
      MessageActionContext(
        isOwn: true, isText: true, hasText: true, hasSelectableText: true, canDelete: true))
    #expect(pages == [[.copy, .selectText, .delete]])
  }

  @Test func anEditedMessageOffersItsHistory() {
    var context = ownText()
    context.isEdited = true
    #expect(MessageActionPages.make(context).flatMap { $0 }.contains(.editHistory))
  }

  @Test func threadsOffAndSaveOffDropThoseRows() {
    var context = ownText()
    context.canOpenThreads = false
    context.canSave = false
    let kinds = MessageActionPages.make(context).flatMap { $0 }
    #expect(!kinds.contains(.replyInThread))
    #expect(!kinds.contains(.save))
    #expect(MessageActionPages.make(context)[0].starts(with: [.reply, .forward, .copy, .info, .pin]))
  }

  @Test func onePageOmitsMore() {
    let pages = MessageActionPages.make(MessageActionContext(hasText: true, canDelete: true))
    #expect(pages == [[.copy, .delete]])
  }
}
