import Testing

@testable import Room

struct MessageActionPagesTests {
  private func ownText() -> MessageActionContext {
    MessageActionContext(
      isSent: true, isOwn: true, isEditable: true, hasText: true, hasSelectableText: true,
      canCompose: true, canForward: true, canPin: true, canOpenThreads: true, canSave: true,
      canDelete: true)
  }

  private func receivedText() -> MessageActionContext {
    var context = ownText()
    context.isOwn = false
    context.canDelete = false
    context.canTranslate = true
    return context
  }

  private func regular(_ page: [MessageActionKind]) -> [MessageActionKind] {
    page.filter { $0 != .delete && $0 != .more }
  }

  @Test func anOwnTextMessageHasTheApprovedPages() {
    #expect(
      MessageActionPages.make(ownText()) == [
        [.reply, .forward, .copy, .info, .save, .delete, .more],
        [.pin, .edit, .replyInThread, .selectText, .select, .delete, .more],
        [.copyLink, .seenBy, .delete, .more],
      ])
  }

  @Test func aReceivedTextMessageKeepsReportAndBlockAndNoDelete() {
    #expect(
      MessageActionPages.make(receivedText()) == [
        [.reply, .forward, .copy, .info, .save, .more],
        [.pin, .translate, .replyInThread, .selectText, .select, .more],
        [.copyLink, .report, .block, .more],
      ])
  }

  @Test func aMediaMessageWithoutTextPacksTheNextActionsForward() {
    let pages = MessageActionPages.make(
      MessageActionContext(
        isSent: true, isOwn: true, hasMedia: true, canSaveToPhotos: true, canCompose: true,
        canForward: true, canPin: true, canOpenThreads: true, canSave: true, canDelete: true))
    #expect(
      pages == [
        [.reply, .forward, .info, .save, .pin, .delete, .more],
        [.replyInThread, .select, .copyLink, .seenBy, .share, .delete, .more],
        [.saveToPhotos, .delete, .more],
      ])
  }

  @Test func aPollOffersEndPollAndCopyOfItsQuestion() {
    var context = ownText()
    context.isEditable = false
    context.hasSelectableText = false
    context.canEndPoll = true
    let kinds = MessageActionPages.make(context).flatMap(regular)
    #expect(kinds.contains(.endPoll))
    #expect(kinds.contains(.copy))
    #expect(!kinds.contains(.edit))
  }

  @Test func aFailedMessageSaysWhyFirstAndFitsOnOnePage() {
    let pages = MessageActionPages.make(
      MessageActionContext(
        isOwn: true, isEditable: true, hasFailure: true, hasText: true, hasSelectableText: true,
        canCompose: true, canPin: true, canDelete: true))
    #expect(pages == [[.sendFailure, .copy, .selectText, .delete]])
  }

  @Test func anUnsentMessageIsOnlyCopySelectTextAndDelete() {
    let pages = MessageActionPages.make(
      MessageActionContext(
        isOwn: true, isEditable: true, hasText: true, hasSelectableText: true, canCompose: true,
        canPin: true, canDelete: true))
    #expect(pages == [[.copy, .selectText, .delete]])
  }

  @Test func withoutRightsThereIsNoPinNoReplyAndNoEdit() {
    var context = ownText()
    context.canPin = false
    context.canCompose = false
    context.isPinned = true
    let kinds = MessageActionPages.make(context).flatMap(regular)
    for kind: MessageActionKind in [.pin, .unpin, .reply, .replyInThread, .edit] {
      #expect(!kinds.contains(kind))
    }
    #expect(kinds.contains(.forward))
  }

  @Test func aMessageWithNothingToForwardHasNoForward() {
    var context = receivedText()
    context.canForward = false
    #expect(!MessageActionPages.make(context).flatMap(regular).contains(.forward))
  }

  @Test func everyActionIsOnExactlyOnePage() {
    var own = ownText()
    own.hasFailure = true
    own.hasMedia = true
    own.canSaveToPhotos = true
    own.canCopyPicture = true
    own.canTranscribe = true
    own.isEdited = true
    own.canEndPoll = true
    own.hasCaption = true
    own.canAddCaption = true
    own.canEditCaption = true
    own.canRemoveCaption = true
    var received = receivedText()
    received.isSaved = true
    received.isPinned = true
    received.canTranslate = false
    received.isTranslated = true
    received.isTranscribed = true
    received.canAssociateMeeting = true
    received.hasMeeting = true
    var translatable = receivedText()
    translatable.canDelete = true
    var seen: Set<MessageActionKind> = []
    for context in [own, received, translatable] {
      let pages = MessageActionPages.make(context)
      let rows = pages.flatMap(regular)
      #expect(Set(rows).count == rows.count)
      #expect(pages.allSatisfy { regular($0).count <= MessageActionPages.regularPerPage })
      #expect(pages.allSatisfy { $0.last == .more })
      #expect(pages.allSatisfy { $0.contains(.delete) == context.canDelete })
      seen.formUnion(pages.joined())
    }
    #expect(seen == Set(MessageActionKind.allCases))
  }

  @Test func moreGoesRoundAndBackGoesOnePageEarlier() {
    var pager = MessageActionPager()
    let leftFirstPage = pager.back(count: 3)
    #expect(!leftFirstPage)
    pager.advance(count: 3)
    pager.advance(count: 3)
    #expect(pager.page == 2)
    let wentBack = pager.back(count: 3)
    #expect(wentBack)
    #expect(pager.page == 1)
    pager.advance(count: 3)
    pager.advance(count: 3)
    #expect(pager.page == 0)
  }

  @Test func aPageThatNoLongerExistsFallsBackToTheLast() {
    var pager = MessageActionPager()
    pager.advance(count: 3)
    pager.advance(count: 3)
    #expect(pager.shown(of: 2) == 1)
    #expect(pager.shown(of: 0) == 0)
  }

  @Test func backStepsFromThePageThatIsShownWhenPagesVanish() {
    var pager = MessageActionPager()
    pager.advance(count: 3)
    pager.advance(count: 3)
    let steppedBack = pager.back(count: 2)
    #expect(steppedBack)
    #expect(pager.page == 0)
    pager.advance(count: 2)
    let fromTheOnlyPage = pager.back(count: 1)
    #expect(!fromTheOnlyPage)
  }
}
