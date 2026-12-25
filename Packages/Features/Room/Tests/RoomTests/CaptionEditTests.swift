import Domain
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct CaptionEditTests {
  private let repository = FakeTimelineRepository()
  private let bob = RoomMember(id: "@bob:example.org", displayName: "Bob", membership: .joined)

  private func viewModel(isArchived: Bool = false) -> RoomViewModel {
    RoomViewModel(
      roomId: "!room:example.org", roomName: "Team", repository: repository,
      media: FakeMediaRepository(), isArchived: isArchived)
  }

  private func message(
    _ body: TimelineMessage.Body, own: Bool = true, eventId: String? = "$1",
    batchId: String? = nil, voice: TimelineMessage.Voice? = nil,
    formatted: AttributedString? = nil
  ) -> TimelineMessage {
    TimelineMessage(
      eventId: eventId, senderId: own ? "@me:example.org" : "@bob:example.org",
      senderName: own ? "Me" : "Bob", isOwn: own, date: .now, body: body, formatted: formatted,
      batchId: batchId, voice: voice)
  }

  private func actions(
    _ message: TimelineMessage, in viewModel: RoomViewModel
  ) -> Set<MessageActionKind> {
    let pages = MessageActionPages.make(viewModel.menuContext(for: message, media: [message]))
    return Set(pages.flatMap { $0 }).intersection([
      .copy, .copyCaption, .edit, .addCaption, .editCaption, .removeCaption,
    ])
  }

  @Test func ownMediaWithoutACaptionOffersToAddOne() {
    let viewModel = viewModel()
    #expect(actions(message(.image(caption: nil)), in: viewModel) == [.addCaption])
    #expect(actions(message(.video(caption: nil)), in: viewModel) == [.addCaption])
    #expect(actions(message(.audio(caption: nil)), in: viewModel) == [.addCaption])
    #expect(actions(message(.file(name: "a.pdf")), in: viewModel) == [.copy, .addCaption])
  }

  @Test func ownMediaWithACaptionOffersToCopyEditAndRemoveIt() {
    let viewModel = viewModel()
    let expected: Set<MessageActionKind> = [.copyCaption, .editCaption, .removeCaption]
    #expect(actions(message(.image(caption: "Sea")), in: viewModel) == expected)
    #expect(actions(message(.file(name: "a.pdf", caption: "Sea")), in: viewModel) == expected)
  }

  @Test func othersMediaOnlyOffersToCopyTheCaption() {
    let viewModel = viewModel()
    #expect(actions(message(.image(caption: "Sea"), own: false), in: viewModel) == [.copyCaption])
    #expect(actions(message(.image(caption: nil), own: false), in: viewModel).isEmpty)
  }

  @Test func anAlbumItemKeepsOnlyCopyCaption() {
    let item = message(.image(caption: "Sea"), batchId: "batch")
    #expect(actions(item, in: viewModel()) == [.copyCaption])
  }

  @Test func voiceMessagesAndStickersGetNoCaptionActions() {
    let voice = message(
      .audio(caption: nil), voice: TimelineMessage.Voice(duration: 3, waveform: []))
    let viewModel = viewModel()
    #expect(actions(voice, in: viewModel).isEmpty)
    #expect(actions(message(.sticker("cat")), in: viewModel).isEmpty)
  }

  @Test func nothingIsChangedBeforeSendingOrWithoutTheRightToSend() {
    #expect(actions(message(.image(caption: nil), eventId: nil), in: viewModel()).isEmpty)
    #expect(actions(message(.image(caption: nil)), in: viewModel(isArchived: true)).isEmpty)
  }

  @Test func theCaptionActionsAreAlsoNamedForVoiceOver() {
    let viewModel = viewModel()
    let own = message(.image(caption: "Sea"))
    let named = NamedMessageAction.list(for: viewModel.menuContext(for: own, media: [own]))
    for kind: MessageActionKind in [.copyCaption, .editCaption, .removeCaption] {
      #expect(named.contains(.menu(kind)))
      #expect(!viewModel.actionTitle(kind, of: own).isEmpty)
    }
  }

  @Test func aSavedCaptionIsSentAndTheDraftComesBack() async {
    let viewModel = viewModel()
    viewModel.draft = "half written"
    viewModel.editCaption(message(.image(caption: "old")))
    #expect(viewModel.draft == "old")
    viewModel.draft = "new"
    await viewModel.send()
    #expect(repository.calls == [.edit("$1", .caption("new"))])
    #expect(viewModel.composerMode == .new)
    #expect(viewModel.draft == "half written")
  }

  @Test func cancellingBringsTheDraftAndItsMentionsBack() {
    let viewModel = viewModel()
    viewModel.draft = "@Bo"
    viewModel.pickMention(bob)
    let draft = viewModel.draft
    viewModel.editCaption(message(.image(caption: nil)))
    #expect(viewModel.draft.isEmpty)
    #expect(viewModel.mentions.isEmpty)
    viewModel.cancelComposerMode()
    #expect(viewModel.draft == draft)
    #expect(viewModel.mentions == [bob])
  }

  @Test func startingAReplyLeavesTheEditAndKeepsTheDraft() {
    let viewModel = viewModel()
    viewModel.draft = "half written"
    viewModel.editCaption(message(.image(caption: "old")))
    viewModel.reply(to: message(.text("hello"), own: false))
    #expect(viewModel.draft == "half written")
  }

  @Test func aMentionPickedForACaptionIsSentAsALink() async {
    let viewModel = viewModel()
    viewModel.editCaption(message(.image(caption: nil)))
    viewModel.draft = "@Bo"
    viewModel.pickMention(bob)
    await viewModel.send()
    #expect(
      repository.calls == [
        .edit("$1", .caption("[Bob](https://matrix.to/#/@bob:example.org)"))
      ])
  }

  @Test func emptyingACaptionAsksBeforeRemovingIt() async {
    let viewModel = viewModel()
    viewModel.draft = "half written"
    viewModel.editCaption(message(.image(caption: "old")))
    viewModel.draft = ""
    #expect(viewModel.canSend)
    await viewModel.send()
    #expect(viewModel.isConfirmingCaptionRemoval)
    #expect(repository.calls.isEmpty)
    await viewModel.confirmCaptionRemoval()
    #expect(repository.calls == [.edit("$1", .caption(nil))])
    #expect(viewModel.composerMode == .new)
    #expect(viewModel.draft == "half written")
  }

  @Test(arguments: [
    TimelineMessage.Body.image(caption: nil), .text("hello"), .emote("waves"),
  ])
  func anEmptyFieldOtherwiseSendsAndDeletesNothing(_ body: TimelineMessage.Body) async {
    let viewModel = viewModel()
    if case .image = body {
      viewModel.editCaption(message(body))
    } else {
      viewModel.edit(message(body))
    }
    viewModel.draft = ""
    #expect(!viewModel.canSend)
    await viewModel.send()
    #expect(!viewModel.isConfirmingCaptionRemoval)
    #expect(repository.calls.isEmpty)
  }

  @Test func removingFromTheMenuSendsNoCaption() async {
    await viewModel().removeCaption(message(.video(caption: "old")))
    #expect(repository.calls == [.edit("$1", .caption(nil))])
  }

  @Test func anEmoteStaysAnEmote() async {
    let viewModel = viewModel()
    viewModel.edit(message(.emote("waves")))
    viewModel.draft = "waves twice"
    await viewModel.send()
    #expect(repository.calls == [.edit("$1", .emote("waves twice"))])
  }

  @Test func aCaptionThatIsTooLongIsRefused() async {
    let viewModel = viewModel()
    viewModel.editCaption(message(.image(caption: nil)))
    viewModel.draft = String(repeating: "a", count: 100_000)
    await viewModel.send()
    #expect(repository.calls.isEmpty)
    #expect(viewModel.errorMessage == "This caption is too long. Shorten it.")
  }

  private func spoilerCaption() -> TimelineMessage {
    var secret = AttributedString("butler")
    secret[SpoilerAttribute.self] = true
    return message(
      .image(caption: "It is the butler"), formatted: AttributedString("It is the ") + secret)
  }

  @Test(arguments: [
    TimelineMessage.Body.text("hello"), .emote("waves"), .image(caption: "old"),
  ])
  func leavingDuringAnEditKeepsTheDraft(_ body: TimelineMessage.Body) async {
    repository.draft = "half written"
    let viewModel = viewModel()
    let shown = Task { await viewModel.start() }
    while viewModel.draft != "half written" { await Task.yield() }
    viewModel.draft = "a whole thought"
    if case .image = body {
      viewModel.editCaption(message(body))
    } else {
      viewModel.edit(message(body))
    }
    repository.finish()
    await shown.value
    #expect(repository.draft == "a whole thought")
  }

  @Test func aSecondEditBeforeTheFirstReturnsKeepsTheDraft() async {
    let viewModel = viewModel()
    let (gate, open) = AsyncStream.makeStream(of: Void.self)
    repository.beforeEditSent = { for await _ in gate {} }
    viewModel.draft = "hello"
    viewModel.editCaption(message(.image(caption: "a")))
    let sending = Task { await viewModel.send() }
    while repository.calls.isEmpty { await Task.yield() }
    viewModel.editCaption(message(.image(caption: "b"), eventId: "$2"))
    open.finish()
    await sending.value
    viewModel.cancelComposerMode()
    #expect(viewModel.draft == "hello")
  }

  @Test func comingBackWithAnEmptiedEditFieldKeepsTheDraftOnce() async {
    let viewModel = viewModel()
    viewModel.draft = "hello"
    viewModel.edit(message(.text("old")))
    viewModel.draft = ""
    for visit in 1...2 {
      let shown = await opened(viewModel, visit: visit)
      repository.finish()
      await shown.value
    }
    viewModel.cancelComposerMode()
    #expect(viewModel.draft == "hello")
  }

  @Test func comingBackWhileAnEditIsOnItsWayKeepsTheDraftOnce() async {
    let viewModel = viewModel()
    let (gate, open) = AsyncStream.makeStream(of: Void.self)
    repository.beforeEditSent = { for await _ in gate {} }
    viewModel.draft = "hello"
    viewModel.edit(message(.text("old")))
    viewModel.draft = "new"
    let sending = Task { await viewModel.send() }
    while !repository.calls.contains(.edit("$1", .text("new"))) { await Task.yield() }
    let first = await opened(viewModel, visit: 1)
    repository.finish()
    while repository.draft != "hello" { await Task.yield() }
    let second = await opened(viewModel, visit: 2)
    open.finish()
    await sending.value
    #expect(viewModel.draft == "hello")
    repository.finish()
    await first.value
    await second.value
  }

  private func opened(_ viewModel: RoomViewModel, visit: Int) async -> Task<Void, Never> {
    let shown = Task { await viewModel.start() }
    while repository.calls.count(where: { $0 == .open }) < visit { await Task.yield() }
    return shown
  }

  @Test func aFailedQueuedEditKeepsTheHeldDraft() async {
    let viewModel = viewModel()
    let (gate, open) = AsyncStream.makeStream(of: Void.self)
    repository.beforeTextSent = { _ in for await _ in gate {} }
    repository.failTexts([.success(())])
    repository.actionResult = .failure(.network)
    viewModel.draft = "one"
    let first = Task { await viewModel.send() }
    while !repository.calls.contains(.send("one")) { await Task.yield() }
    viewModel.draft = "hello"
    viewModel.edit(message(.text("old")))
    viewModel.draft = "new"
    let second = Task { await viewModel.send() }
    while !viewModel.draft.isEmpty { await Task.yield() }
    open.finish()
    await first.value
    await second.value
    #expect(viewModel.draft == "new")
    #expect(viewModel.composerMode.isEdit)
    #expect(repository.draft == "hello")
    viewModel.cancelComposerMode()
    #expect(viewModel.draft == "hello")
  }

  @Test func aFailedCaptionSendGivesTheTextBackAndKeepsTheHeldDraft() async {
    repository.actionResult = .failure(.network)
    let viewModel = viewModel()
    viewModel.draft = "hello"
    viewModel.editCaption(message(.image(caption: "old")))
    viewModel.draft = "new"
    await viewModel.send()
    #expect(viewModel.draft == "new")
    #expect(viewModel.composerMode.isEdit)
    viewModel.cancelComposerMode()
    #expect(viewModel.draft == "hello")
  }

  @Test func aCaptionWithASpoilerCanBeRemovedOrCopiedButNotEdited() {
    let viewModel = viewModel()
    let spoiled = spoilerCaption()
    #expect(actions(spoiled, in: viewModel) == [.copyCaption, .removeCaption])
    let named = NamedMessageAction.list(
      for: viewModel.menuContext(for: spoiled, media: [spoiled]))
    #expect(!named.contains(.menu(.editCaption)))
    viewModel.editCaption(spoiled)
    #expect(viewModel.composerMode == .new)
  }

  @Test func aSpoilerInAnAlbumCaptionStaysHidden() {
    let album = [message(.image(caption: nil), eventId: "$0"), spoilerCaption()]
    #expect(RoomViewModel.caption(in: album) == "It is the Spoiler")
  }

  @Test func theVoiceOverLabelOfATextNamesTheSpoilerOnce() {
    var secret = AttributedString("butler ")
    secret[SpoilerAttribute.self] = true
    var bold = AttributedString("again")
    bold[SpoilerAttribute.self] = true
    bold.inlinePresentationIntent = .stronglyEmphasized
    let text = AttributedString("It is the ") + secret + bold + AttributedString("!")
    #expect(MessageBody.spoken(text) == "It is the Spoiler!")
  }

  @Test func copyingAndReplyingKeepASpoilerHidden() {
    var secret = AttributedString("ending")
    secret[SpoilerAttribute.self] = true
    let spoiled = message(.text("The ending"), formatted: AttributedString("The ") + secret)
    let viewModel = viewModel()
    viewModel.reply(to: spoiled)
    guard case .reply(_, let quoted) = viewModel.composerMode else {
      Issue.record("not replying")
      return
    }
    #expect(quoted.text == "The Spoiler")
    viewModel.toggleSelection(spoiled)
    #expect(viewModel.selectionText == "Me: The Spoiler")
    #expect(RoomViewModel.translationSource(of: spoiled) == "The Spoiler")
    viewModel.edit(spoiled)
    #expect(viewModel.draft == "The ending")
  }

  @Test func thePinnedLineKeepsASpoilerHidden() {
    #expect(RoomViewModel.pinnedLine(of: spoilerCaption()) == "It is the Spoiler")
  }

  @Test func aSpoilerInACaptionIsNeitherShownCopiedNorSpoken() {
    let spoiled = spoilerCaption()
    let shown = MessageRow.captionBody("It is the butler", of: spoiled)
    #expect(shown.formatted?.hasSpoiler == true)
    #expect(RoomViewModel.caption(in: [spoiled]) == "It is the Spoiler")
    #expect(
      MessageMediaView.accessibilityLabel(of: spoiled.body, formatted: spoiled.formatted)
        == "It is the Spoiler")
  }

  @Test func theRowShowsAFilesCaption() {
    #expect(MessageRow.caption(of: .file(name: "a.pdf", caption: "Minutes")) == "Minutes")
    #expect(MessageRow.caption(of: .audio(caption: "Song")) == "Song")
  }
}
