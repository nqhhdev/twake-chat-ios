import Domain
import Foundation
import Testing

@testable import MatrixData

/// The room summary mapper with `LatestEventValue` fixtures. The SDK values are written as implicit enum members of the
/// mapper's parameter types, so this file does not import the SDK (ADR 0006, scripts/check-architecture.sh rule 1).
/// Only enum cases can be built here: the SDK's struct initializers (`MsgLikeContent`, `MessageContent`) live in the
/// SDK binary, which this bundle does not link, so the message-text path is covered by `RoomListIntegrationTests`.
struct RoomSummaryMapperTests {
  private let id = "!room:example.org"
  /// 2023-11-14T22:13:20.123Z in milliseconds, as the SDK's `Timestamp`.
  private let millis: UInt64 = 1_700_000_000_123
  private var date: Date { Date(timeIntervalSince1970: 1_700_000_000.123) }

  @Test func aRoomCallMarksAJoinedRoomOnly() {
    #expect(RoomSummaryMapper.hasActiveCall(hasRoomCall: true, membership: .joined, isSpace: false))
    #expect(
      !RoomSummaryMapper.hasActiveCall(hasRoomCall: false, membership: .joined, isSpace: false))
    #expect(
      !RoomSummaryMapper.hasActiveCall(hasRoomCall: true, membership: .invited, isSpace: false))
    #expect(!RoomSummaryMapper.hasActiveCall(hasRoomCall: true, membership: .left, isSpace: false))
    #expect(!RoomSummaryMapper.hasActiveCall(hasRoomCall: true, membership: .joined, isSpace: true))
  }

  @Test func noLatestEvent() {
    let summary = RoomSummaryMapper.summary(id: id, displayName: "Team", latestEvent: .none)
    #expect(
      summary
        == RoomSummary(
          id: id, name: "Team", lastMessageText: nil, lastMessageSender: nil, lastActivity: nil))
  }

  @Test func aRoomWithoutANameShowsAPlaceholderAndNotItsId() {
    for displayName in [nil, ""] {
      let summary = RoomSummaryMapper.summary(id: id, displayName: displayName, latestEvent: .none)
      #expect(summary.name == "Unnamed chat")
    }
  }

  @Test func aNamelessListingFallsBackToItsAlias() {
    #expect(RoomSummaryMapper.name("", else: "#team:example.org") == "#team:example.org")
    #expect(RoomSummaryMapper.name(nil, else: nil) == "Unnamed chat")
  }

  @Test func aRemoteEventFromAKnownProfile() {
    let summary = RoomSummaryMapper.summary(
      id: id, displayName: "Team",
      latestEvent: .remote(
        timestamp: millis, sender: "@bob:example.org", isOwn: false,
        profile: .ready(
          displayName: "Bob", displayNameAmbiguous: false, avatarUrl: nil, status: nil, call: nil),
        content: .callInvite))
    #expect(
      summary
        == RoomSummary(
          id: id, name: "Team", lastMessageText: nil, lastMessageSender: "Bob", lastActivity: date,
          lastMessageKind: .call))
  }

  @Test(arguments: [false, true])
  func theSenderIdWhenTheProfileHasNoName(ready: Bool) {
    let summary = RoomSummaryMapper.summary(
      id: id, displayName: "Team",
      latestEvent: .local(
        timestamp: millis, sender: "@me:example.org",
        profile: ready
          ? .ready(
            displayName: nil, displayNameAmbiguous: false, avatarUrl: nil, status: nil, call: nil)
          : .unavailable,
        content: .rtcNotification(
          callIntent: nil, declinedBy: [], activeMembers: [], callStartTsMillis: nil,
          isJoined: false), state: .isSending))
    #expect(summary.lastMessageSender == "@me:example.org")
    #expect(summary.lastActivity == date)
  }

  @Test func nonMessageContentHasNoText() {
    let summary = RoomSummaryMapper.summary(
      id: id, displayName: "Team",
      latestEvent: .remote(
        timestamp: millis, sender: "@bob:example.org", isOwn: false, profile: .pending,
        content: .profileChange(
          displayName: "Bob", prevDisplayName: nil, avatarUrl: nil, prevAvatarUrl: nil)))
    #expect(summary.lastMessageText == nil)
    #expect(summary.lastMessageSender == "@bob:example.org")
  }

  // MARK: Tester (TWAK-66). The message-text path cannot be built here: the SDK struct initializers are dead-stripped
  // from the MatrixData product this bundle links (tried: undefined symbols), so `RoomListIntegrationTests` covers it.

  /// A loaded profile with an empty display name falls back to the sender id, as a missing one does.
  @Test func anEmptyProfileNameFallsBackToTheSenderId() {
    let summary = RoomSummaryMapper.summary(
      id: id, displayName: "Team",
      latestEvent: .remote(
        timestamp: millis, sender: "@bob:example.org", isOwn: false,
        profile: .ready(
          displayName: "", displayNameAmbiguous: false, avatarUrl: nil, status: nil, call: nil),
        content: .callInvite))
    #expect(summary.lastMessageSender == "@bob:example.org")
  }

  @Test func anInviteHasNeitherDateNorMessage() {
    let summary = RoomSummaryMapper.summary(
      id: id, displayName: "Team",
      latestEvent: .remoteInvite(inviter: "@bob:example.org", inviterProfile: .pending))
    #expect(summary.name == "Team")
    #expect(summary.lastMessageText == nil)
    #expect(summary.lastMessageSender == nil)
    #expect(summary.lastActivity == nil)
  }

  // MARK: The row's own-message mark and the kinds that need no SDK struct.

  /// A local event is still in the send queue: it is the user's, and its state is the queue's.
  @Test func aLocalEventIsOwnWithTheQueueState() {
    func ownState(_ summary: RoomSummary) -> (Bool, RoomSummary.SendState?) {
      (summary.isLastMessageOwn, summary.lastMessageSendState)
    }
    let sending = RoomSummaryMapper.summary(
      id: id, displayName: "Team",
      latestEvent: .local(
        timestamp: millis, sender: "@me:example.org", profile: .pending, content: .callInvite,
        state: .isSending))
    let sent = RoomSummaryMapper.summary(
      id: id, displayName: "Team",
      latestEvent: .local(
        timestamp: millis, sender: "@me:example.org", profile: .pending, content: .callInvite,
        state: .hasBeenSent))
    let failed = RoomSummaryMapper.summary(
      id: id, displayName: "Team",
      latestEvent: .local(
        timestamp: millis, sender: "@me:example.org", profile: .pending, content: .callInvite,
        state: .cannotBeSent))
    #expect(ownState(sending) == (true, .sending))
    #expect(ownState(sent) == (true, .sent))
    #expect(ownState(failed) == (true, .failed))
  }

  /// A remote event of the user's is sent; someone else's has no send state.
  @Test(arguments: [false, true])
  func aRemoteEventIsSentOnlyWhenOwn(isOwn: Bool) {
    let summary = RoomSummaryMapper.summary(
      id: id, displayName: "Team",
      latestEvent: .remote(
        timestamp: millis, sender: "@bob:example.org", isOwn: isOwn, profile: .pending,
        content: .callInvite))
    #expect(summary.isLastMessageOwn == isOwn)
    #expect(summary.lastMessageSendState == (isOwn ? .sent : nil))
  }

  /// A poll cannot be built here: `PollAnswer` is an SDK struct this bundle does not link.
  @Test func aDeletedMessageIsNamed() {
    #expect(RoomSummaryMapper.message(ofKind: .redacted)?.kind == .deleted)
    #expect(RoomSummaryMapper.message(ofKind: .redacted)?.text == nil)
  }

  @Test func anEventThatIsNotAMessageHasNoKind() {
    #expect(
      RoomSummaryMapper.message(
        of: .roomMembership(
          userId: "@bob:example.org", userDisplayName: nil, change: nil, reason: nil)) == nil)
  }

  @Test func aCallIsNamedByWhatItRangFor() {
    for (intent, kind) in [
      ("audio", RoomSummary.MessageKind.voiceCall), ("video", .videoCall), (nil, .call),
    ] as [(String?, RoomSummary.MessageKind)] {
      let message = RoomSummaryMapper.message(
        of: .rtcNotification(
          callIntent: intent, declinedBy: [], activeMembers: [], callStartTsMillis: nil,
          isJoined: false))
      #expect(message?.kind == kind)
      #expect(message?.text == nil)
    }
    #expect(RoomSummaryMapper.message(of: .callInvite)?.kind == .call)
  }

  @Test func aBodyThatOpensWithTheFallbackQuoteIsRecognised() {
    #expect(RoomSummaryMapper.opensWithReplyFallback("> <@bob:example.org> When?\n\nAt noon"))
    #expect(!RoomSummaryMapper.opensWithReplyFallback("> a quote I typed\n\nmy answer"))
    #expect(!RoomSummaryMapper.opensWithReplyFallback("At noon"))
  }

  @Test func aReplyFallbackIsLeftOut() {
    let reply = "> <@bob:example.org> Lunch?\n> Where?\n\nAt noon"
    #expect(RoomSummaryMapper.withoutReplyFallback(reply) == "At noon")
    #expect(RoomSummaryMapper.withoutReplyFallback("At noon") == "At noon")
    #expect(RoomSummaryMapper.withoutReplyFallback("> only a quote") == "> only a quote")
  }

  private let spoiled = "it is <span data-mx-spoiler>secret</span>"

  @Test func theChatListRowKeepsASpoilerHidden() {
    let row = RoomSummaryMapper.row(.text, "it is secret", html: spoiled)
    #expect(row.text == "it is Spoiler")
    #expect(RoomSummaryMapper.row(.text, "it is **plain**", html: nil).text == "it is **plain**")
  }

  @Test func theNotificationTextKeepsASpoilerHidden() {
    #expect(
      NotificationContentProxy.textBody("it is secret", html: spoiled) == "it is Spoiler")
    #expect(
      NotificationContentProxy.textBody("it is secret", html: spoiled, isEmote: true)
        == "* it is Spoiler")
  }

  @Test func theReplyAndThreadLineKeepsASpoilerHidden() {
    #expect(
      TimelineItemMapper.line(.text("it is secret"), html: spoiled) == "it is Spoiler")
    #expect(TimelineItemMapper.line(.file(name: "a.pdf"), html: nil) == "📁 a.pdf")
  }

  @Test func aSpoilerMadeOfEmojisIsNotShownLarge() {
    var secret = AttributedString("😀")
    #expect(
      TimelineItemMapper.isEmojiOnly(
        .text("😀"), formatted: secret, containsOnlyEmojis: { true }))
    secret[SpoilerAttribute.self] = true
    #expect(
      !TimelineItemMapper.isEmojiOnly(
        .text("😀"), formatted: secret, containsOnlyEmojis: { true }))
  }
}
