import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct MessageAccessibilityTests {
  private func message(
    eventId: String? = "$1", own: Bool = true, body: TimelineMessage.Body = .text("Hi"),
    sendState: TimelineMessage.SendState = .sent, transactionId: String? = nil,
    sendFailure: SendFailure? = nil, threadRootId: String? = nil, isEdited: Bool = false,
    reactions: [TimelineMessage.Reaction] = [], formatted: AttributedString? = nil
  ) -> TimelineMessage {
    TimelineMessage(
      eventId: eventId, senderId: own ? "@me:example.org" : "@bob:example.org",
      senderName: own ? "Me" : "Bob", isOwn: own, date: Date(timeIntervalSince1970: 0), body: body,
      isEdited: isEdited, reactions: reactions, sendState: sendState, formatted: formatted,
      threadRootId: threadRootId, transactionId: transactionId, sendFailure: sendFailure)
  }

  private func viewModel(archived: Bool = false) -> RoomViewModel {
    RoomViewModel(
      roomId: "!r", roomName: "Team", repository: FakeTimelineRepository(),
      media: FakeMediaRepository(), isArchived: archived)
  }

  private func examples() -> [TimelineMessage] {
    [
      message(), message(own: false), message(body: .redacted),
      message(own: false, body: .unableToDecrypt(.unknown)),
      message(eventId: nil, sendState: .failed(isRecoverable: false), transactionId: "t"),
      message(own: false, threadRootId: "$root"),
    ]
  }

  @Test func theNamedActionsAreTheMenusActions() {
    let room = viewModel()
    for example in examples() {
      let context = room.menuContext(for: example, media: [example])
      var menu: [MessageActionKind] = []
      for kind in MessageActionPages.make(context).flatMap({ $0 })
      where kind != .more && !menu.contains(kind) {
        menu.append(kind)
      }
      let named = NamedMessageAction.list(for: context).compactMap(\.kind)

      #expect(Set(named) == Set(menu))
      #expect(named.count == menu.count)
      #expect(named.filter { $0 != .delete } == menu.filter { $0 != .delete })
    }
  }

  @Test func replyComesFirstAndReactNext() {
    let room = viewModel()
    let example = message(own: false)
    let list = NamedMessageAction.list(for: room.menuContext(for: example, media: [example]))

    #expect(list.prefix(2) == [.menu(.reply), .react])
  }

  @Test func someoneElsesMessageOffersNoEdit() {
    let room = viewModel()
    let example = message(own: false)
    let list = NamedMessageAction.list(for: room.menuContext(for: example, media: [example]))

    #expect(!list.contains(.menu(.edit)))
    #expect(!list.contains(.menu(.delete)))
    #expect(list.contains(.menu(.report)))
  }

  @Test func anUnsentMessageCannotBeReactedTo() {
    let room = viewModel()
    let example = message(
      eventId: nil, sendState: .failed(isRecoverable: false), transactionId: "t")
    let list = NamedMessageAction.list(for: room.menuContext(for: example, media: [example]))

    #expect(!list.contains(.react))
    #expect(list.contains(.menu(.delete)))
  }

  @Test func reportAndBlockOnlyAskTheScreenToConfirm() {
    let room = viewModel()
    let example = message(own: false)

    #expect(room.perform(.report, on: example, media: [example]) == .report(example))
    #expect(room.perform(.block, on: example, media: [example]) == .block(example))
    #expect(room.perform(.forward, on: example, media: [example]) == .forward([example]))
    #expect(room.perform(.selectText, on: example, media: [example]) == .selectText(example))
    #expect(room.perform(.reply, on: example, media: [example]) == nil)
    #expect(room.composerMode != .new)
  }

  @Test func theDetailsSayWhoWhenEditedDeliveryAndReactions() {
    let example = message(
      isEdited: true,
      reactions: [.init(key: "👍", count: 2, includesOwn: false)])
    let details = MessageSpokenDetail.list(for: example, isRead: true)

    #expect(details.map(\.id) == [.sender, .time, .edited, .delivery, .reactions])
    #expect(details.first { $0.id == .sender }?.value == "Me")
    #expect(details.first { $0.id == .delivery }?.value == "Read")
    #expect(details.first { $0.id == .reactions }?.value == "👍 2")
  }

  @Test func someoneElsesPlainMessageHasOnlySenderAndTime() {
    let details = MessageSpokenDetail.list(for: message(own: false), isRead: false)

    #expect(details.map(\.id) == [.sender, .time])
  }

  @Test func theAnnouncementNamesTheSenderAndTheText() {
    #expect(IncomingAnnouncement.message(message(own: false)).spoken == "Bob: Hi")
    #expect(
      IncomingAnnouncement.message(message(own: false, body: .audio(caption: nil))).spoken
        == "Bob: Audio")
    #expect(IncomingAnnouncement.several(5).spoken == "5 new messages")
  }

  @Test func theAnnouncementKeepsSpoilersHidden() {
    var secret = AttributedString("ending")
    secret[SpoilerAttribute.self] = true
    let formatted = AttributedString("The ") + secret
    let example = message(own: false, body: .text("The ending"), formatted: formatted)

    #expect(IncomingAnnouncement.message(example).spoken == "Bob: The Spoiler")
  }
}
