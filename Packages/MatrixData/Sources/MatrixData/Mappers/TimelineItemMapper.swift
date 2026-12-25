import Domain
import Foundation
import MatrixRustSDK

/// Builds Domain `TimelineItem` values from SDK timeline items (ADR 0006). Room events become the one-line notices of
/// the Flutter app (`assets/l10n/intl_en.arb`: joinedTheChat, userLeftTheChat, …). Nothing here logs: items hold
/// message content (ADR 0009).
enum TimelineItemMapper {
  /// `nil` for an SDK item the room screen does not show. `ownUserId` tells which reactions the user sent.
  /// A single event as a message, for the pinned messages; `nil` when it is not message-like.
  static func message(
    from event: EventTimelineItem, ownUserId: String?, marks: EventMarks = EventMarks()
  ) -> TimelineMessage? {
    guard case .msgLike(let content) = event.content else { return nil }
    return message(
      event, content, sender: name(event.sender, event.senderProfile), ownUserId: ownUserId,
      marks: marks)
  }

  private static func senderAvatar(_ profile: ProfileDetails) -> MediaReference? {
    guard case .ready(_, _, let url, _, _) = profile else { return nil }
    return RoomSummaryMapper.avatar(url)
  }

  /// A short text made only of emojis (up to three), which the room shows large.
  static func isEmojiOnly(
    _ body: TimelineMessage.Body, formatted: AttributedString?, containsOnlyEmojis: () -> Bool
  ) -> Bool {
    guard case .text(let text) = body, text.count <= 3, formatted?.hasSpoiler != true else {
      return false
    }
    return containsOnlyEmojis()
  }

  static func item(
    _ item: MatrixRustSDK.TimelineItem, ownUserId: String?, marks: EventMarks = EventMarks()
  ) -> Domain.TimelineItem? {
    var mapped = untaggedItem(item, ownUserId: ownUserId, marks: marks)
    if case .eventId(let eventId)? = item.asEvent()?.eventOrTransactionId {
      mapped?.eventId = eventId
    }
    return mapped
  }

  private static func untaggedItem(
    _ item: MatrixRustSDK.TimelineItem, ownUserId: String?, marks: EventMarks
  ) -> Domain.TimelineItem? {
    let id = item.uniqueId().id
    if let virtual = item.asVirtual() {
      switch virtual {
      case .dateDivider(let ts): return .init(id: id, kind: .dayDivider(date(ts)))
      case .readMarker: return .init(id: id, kind: .readMarker)
      case .timelineStart: return .init(id: id, kind: .timelineStart)
      @unknown default: return nil
      }
    }
    guard let event = item.asEvent() else { return nil }
    let sender = name(event.sender, event.senderProfile)
    switch event.content {
    case .msgLike(let content):
      let message = message(
        event, content, sender: sender, ownUserId: ownUserId, marks: marks)
      return .init(id: id, kind: .message(message))
    case .roomMembership(let userId, let userDisplayName, let change, _):
      let target = userDisplayName.flatMap { $0.isEmpty ? nil : $0 } ?? userId
      return membership(change, sender: sender, target: target).map {
        .init(id: id, kind: .stateNotice($0))
      }
    case .profileChange(let displayName, let previous, let avatar, let previousAvatar):
      if let displayName, displayName != previous {
        return .init(
          id: id,
          kind: .stateNotice("\(previous ?? sender) changed their displayname to: '\(displayName)'")
        )
      }
      if avatar != previousAvatar {
        return .init(id: id, kind: .stateNotice("\(sender) changed their avatar"))
      }
      return nil
    case .callInvite:
      return .init(id: id, kind: .stateNotice("\(sender) started a call"))
    case .rtcNotification(let intent, let declinedBy, let activeMembers, _, _):
      return .init(
        id: id,
        kind: .call(
          call(
            sender: sender, isOwn: event.isOwn, date: date(event.timestamp), intent: intent,
            declinedBy: declinedBy, activeMembers: activeMembers, ownUserId: ownUserId)))
    case .state(_, .custom(let eventType)) where CallEvents.isCallEvent(eventType):
      return nil
    case .state(_, let content):
      return state(content, sender: sender).map {
        .init(id: id, kind: .stateNotice($0.text), visibility: $0.visibility)
      }
    case .failedToParseMessageLike(let eventType, _), .failedToParseState(let eventType, _, _):
      if CallEvents.isCallEvent(eventType) {
        return CallEvents.notice(eventType, sender: sender).map {
          .init(id: id, kind: .stateNotice($0))
        }
      }
      return .init(id: id, kind: .stateNotice(unknown(eventType)), visibility: .unknown)
    default:
      return nil
    }
  }

  static func call(
    sender: String, isOwn: Bool, date: Date, intent: String?, declinedBy: [String],
    activeMembers: [String], ownUserId: String?
  ) -> TimelineCall {
    TimelineCall(
      senderName: sender, isOwn: isOwn, date: date, media: TimelineCall.Media(intent: intent),
      hasMembers: !activeMembers.isEmpty,
      isDeclinedByOwnUser: declinedBy.contains { $0 == ownUserId },
      isDeclinedByOthers: declinedBy.contains { $0 != ownUserId })
  }

  private static func message(
    _ event: EventTimelineItem, _ content: MsgLikeContent, sender: String, ownUserId: String?,
    marks: EventMarks
  ) -> TimelineMessage {
    let eventId: String? =
      if case .eventId(let value) = event.eventOrTransactionId { value } else { nil }
    let transactionId: String? =
      if case .transactionId(let value) = event.eventOrTransactionId { value } else { nil }
    var isEdited = false
    var media: MediaReference?
    var formatted: AttributedString?
    var poll: Domain.Poll?
    let body: TimelineMessage.Body
    switch content.kind {
    case .message(let message):
      isEdited = message.isEdited
      body = Self.body(message.msgType)
      media = Self.media(message.msgType)
      formatted = Self.formatted(message.msgType)
    case .sticker(let text, let info, let source):
      body = .sticker(text)
      media = reference(
        source, info.thumbnailSource, info.mimetype, info.size, info.width, info.height)
    case .poll(
      let question, let kind, let maxSelections, let answers, let votes, let endTime, let edited):
      body = .poll(question: question)
      isEdited = edited
      poll = Self.poll(
        question: question, isDisclosed: kind == .disclosed, maxSelections: maxSelections,
        answers: answers.map { ($0.id, $0.text) }, votes: votes, isEnded: endTime != nil,
        ownUserId: ownUserId)
    case .redacted: body = .redacted
    case .unableToDecrypt(let encrypted): body = .unableToDecrypt(undecryptableReason(encrypted))
    default: body = .unsupported
    }
    let reactions = event.reactions.map { reaction in
      TimelineMessage.Reaction(
        key: reaction.key, count: reaction.senders.count,
        includesOwn: reaction.senders.contains { $0.senderId == ownUserId },
        senderIds: reaction.senders.sorted { $0.timestamp < $1.timestamp }.map(\.senderId))
    }
    return TimelineMessage(
      eventId: eventId, senderId: event.sender, senderName: sender, isOwn: event.isOwn,
      date: date(event.timestamp), body: body, isEdited: isEdited, reactions: reactions,
      reply: content.inReplyTo.map(reply), sendState: sendState(event.localSendState), media: media,
      isEmojiOnly: isEmojiOnly(
        body, formatted: formatted,
        containsOnlyEmojis: { event.lazyProvider.containsOnlyEmojis() }),
      senderAvatar: senderAvatar(event.senderProfile),
      readCount: event.readReceipts.keys.filter { $0 != ownUserId }.count,
      readerIds: event.readReceipts.keys.filter { $0 != ownUserId }.sorted(),
      replyToEventId: content.inReplyTo?.eventId(), formatted: formatted,
      uploadProgress: uploadProgress(event.localSendState), poll: poll,
      thread: content.threadSummary.map(thread), threadRootId: content.threadRoot,
      batchId: batchId(body, event, marks), transactionId: transactionId,
      call: call(body, isEdited: isEdited, event, marks),
      voice: voice(content.kind), sendFailure: sendFailure(event.localSendState),
      meeting: meeting(body, isEdited: isEdited, event, marks))
  }

  static func voice(_ kind: MsgLikeKind) -> TimelineMessage.Voice? {
    guard case .message(let message) = kind, case .audio(let audio) = message.msgType,
      audio.voice != nil || audio.audio != nil
    else { return nil }
    return TimelineMessage.Voice(
      duration: audio.info?.duration ?? audio.audio?.duration,
      waveform: TimelineMessage.Voice.waveform(amplitudes: audio.audio?.waveform ?? []))
  }

  private static func call(
    _ body: TimelineMessage.Body, isEdited: Bool, _ event: EventTimelineItem, _ marks: EventMarks
  ) -> TimelineMessage.Call? {
    guard case .text(let text) = body, isEdited || CallEvents.mayMark(text) else { return nil }
    return marks.call(of: event)
  }

  private static func batchId(
    _ body: TimelineMessage.Body, _ event: EventTimelineItem, _ marks: EventMarks
  ) -> String? {
    switch body {
    case .image, .video, .audio, .file: break
    default: return nil
    }
    return marks.batchId(of: event)
  }

  private static func thread(_ summary: ThreadSummary) -> TimelineMessage.ThreadPreview {
    let latest = embedded(summary.latestEvent())
    return .init(
      replyCount: Int(clamping: summary.numReplies()), latestSenderName: latest?.senderName,
      latestText: latest?.text)
  }

  /// A poll's answers with their voters, as the SDK counts the votes (answer id → voters).
  static func poll(
    question: String, isDisclosed: Bool, maxSelections: UInt64,
    answers: [(id: String, text: String)],
    votes: [String: [String]], isEnded: Bool, ownUserId: String?
  ) -> Domain.Poll {
    let own = Set(votes.filter { $0.value.contains { $0 == ownUserId } }.map(\.key))
    return Domain.Poll(
      question: question,
      answers: answers.map { .init(id: $0.id, text: $0.text, voterIds: votes[$0.id] ?? []) },
      maxSelections: Int(clamping: maxSelections), isDisclosed: isDisclosed, isEnded: isEnded,
      ownAnswerIds: own)
  }

  /// The share of a media upload done, from the send queue's local echo; `nil` when nothing is uploading.
  static func uploadProgress(_ state: EventSendState?) -> Double? {
    guard case .notSentYet(let progress?) = state, progress.progress.total > 0 else { return nil }
    return min(1, Double(progress.progress.current) / Double(progress.progress.total))
  }

  static func formatted(_ type: MessageType) -> AttributedString? {
    let formatted: FormattedBody? =
      switch type {
      case .text(let content): content.formatted
      case .emote(let content): content.formatted
      case .notice(let content): content.formatted
      case .image(let content): content.formattedCaption
      case .video(let content): content.formattedCaption
      case .audio(let content): content.formattedCaption
      case .file(let content): content.formattedCaption
      default: nil
      }
    guard let formatted, case .html = formatted.format, !formatted.body.isEmpty else { return nil }
    let rendered = MatrixHTML.attributedString(from: formatted.body)
    return rendered.characters.isEmpty ? nil : rendered
  }

  static func formattedHTML(_ type: MessageType) -> String? {
    let formatted: FormattedBody? =
      switch type {
      case .text(let content): content.formatted
      case .emote(let content): content.formatted
      case .notice(let content): content.formatted
      case .image(let content): content.formattedCaption
      case .video(let content): content.formattedCaption
      case .audio(let content): content.formattedCaption
      case .gallery(let content): content.formatted
      default: nil
      }
    guard let formatted, case .html = formatted.format else { return nil }
    return formatted.body
  }

  static func body(_ type: MessageType) -> TimelineMessage.Body {
    switch type {
    case .text(let content): .text(content.body)
    case .emote(let content): .emote(content.body)
    case .notice(let content): .notice(content.body)
    case .image(let content): .image(caption: content.caption)
    case .video(let content): .video(caption: content.caption)
    case .audio(let content): .audio(caption: content.caption)
    case .file(let content): .file(name: content.filename, caption: content.caption)
    case .location(let content): .location(content.body, place: GeoPoint(geoUri: content.geoUri))
    case .other(_, let body): .text(body)
    default: .unsupported
    }
  }

  /// The media of a picture, video, voice message or file; `nil` for the other message types.
  static func media(_ type: MessageType) -> MediaReference? {
    switch type {
    case .image(let content):
      let info = content.info
      return reference(
        content.source, info?.thumbnailSource,
        gifAware(info?.mimetype, fileName: content.filename), info?.size, info?.width,
        info?.height,
        blurhash: info?.blurhash)
    case .video(let content):
      let info = content.info
      return reference(
        content.source, info?.thumbnailSource, info?.mimetype, info?.size, info?.width,
        info?.height,
        blurhash: info?.blurhash)
    case .audio(let content):
      return reference(content.source, nil, content.info?.mimetype, content.info?.size, nil, nil)
    case .file(let content):
      let info = content.info
      return reference(
        content.source, info?.thumbnailSource,
        gifAware(info?.mimetype, fileName: content.filename), info?.size, nil, nil)
    default:
      return nil
    }
  }

  static func gifAware(_ mimeType: String?, fileName: String) -> String? {
    let isUnnamed = mimeType == nil || mimeType == "application/octet-stream"
    return isUnnamed && GifFormat.isGif(mimeType: nil, fileName: fileName)
      ? GifFormat.mimeType : mimeType
  }

  private static func reference(
    _ source: MediaSource, _ thumbnail: MediaSource?, _ mimeType: String?, _ size: UInt64?,
    _ width: UInt64?,
    _ height: UInt64?, blurhash: String? = nil
  ) -> MediaReference {
    MediaReference(
      source: source.toJson(), thumbnailSource: thumbnail?.toJson(), mimeType: mimeType,
      size: size.map { Int(clamping: $0) }, width: width.map { Int(clamping: $0) },
      height: height.map { Int(clamping: $0) }, blurhash: blurhash.flatMap { $0.isEmpty ? nil : $0 }
    )
  }

  private static func reply(_ details: InReplyToDetails) -> TimelineMessage.Reply {
    embedded(details.event()) ?? .init(senderName: "", text: nil)
  }

  /// The sender and one line of an event another one points at (a reply's original, a thread's latest reply), or
  /// `nil` while it is not loaded.
  private static func embedded(_ details: EmbeddedEventDetails) -> TimelineMessage.Reply? {
    switch details {
    case .ready(let content, let sender, let profile, _, _):
      let text = line(of: content)
      return .init(senderName: name(sender, profile), text: text)
    default:
      return nil
    }
  }

  /// One line for an event's content, as a reply preview or a thread list shows it; `nil` for content that has none.
  static func line(of content: TimelineItemContent) -> String? {
    var text: String?
    if case .msgLike(let msgLike) = content {
      switch msgLike.kind {
      case .message(let message):
        text = line(body(message.msgType), html: formattedHTML(message.msgType))
      case .sticker(let body, _, _): text = body
      case .poll(let question, _, _, _, _, _, _): text = question
      case .redacted: text = localized("This message has been deleted")
      case .unableToDecrypt: text = localized("Waiting for this message")
      default: text = nil
      }
    }
    return text
  }

  static func line(_ body: TimelineMessage.Body, html: String?) -> String {
    if case .file = body { return preview(body) }
    return MatrixHTML.spoilerFreeText(of: html) ?? preview(body)
  }

  /// One line for a message body, as reply previews show it.
  static func preview(_ body: TimelineMessage.Body) -> String {
    switch body {
    case .text(let text), .emote(let text), .notice(let text), .location(let text, _),
      .sticker(let text):
      text
    case .image(let caption): caption ?? localized("🖼️ Picture")
    case .video(let caption): caption ?? localized("🎥 Video")
    case .audio(let caption): caption ?? localized("🎤 Audio")
    case .file(let name, _): "📁 \(name)"
    case .poll(let question): question
    case .redacted: localized("This message has been deleted")
    case .unableToDecrypt: localized("Waiting for this message")
    case .unsupported: localized("Unknown event")
    }
  }

  private static func membership(_ change: MembershipChange?, sender: String, target: String)
    -> String?
  {
    switch change {
    case .joined: localized("👋 \(target) joined the chat")
    case .left: localized("🚪 \(target) left the chat")
    case .banned, .kickedAndBanned: localized("🚫 \(sender) banned \(target)")
    case .unbanned: localized("\(sender) unbanned \(target)")
    case .kicked: localized("👞 \(sender) kicked \(target)")
    case .invited: localized("📩 \(sender) invited \(target)")
    case .invitationAccepted: localized("👍 \(target) accepted the invitation")
    case .invitationRejected: localized("\(target) rejected the invitation")
    default: nil
    }
  }

  /// A room state event as a notice, and which chat setting can hide it (Flutter `EventTypeRules`): the room's name,
  /// picture and creation always show; its settings are unimportant; pinned messages, aliases and server rules never
  /// show; any other kind is unknown.
  static func state(_ content: OtherState, sender: String) -> (
    text: String, visibility: Domain.TimelineItem.Visibility
  )? {
    switch content {
    case .roomCreate: (localized("💬 \(sender) created the chat"), .always)
    case .roomName(let name?): (localized("\(sender) changed the chat name to: '\(name)'"), .always)
    case .roomAvatar: (localized("\(sender) changed the chat avatar"), .always)
    case .roomEncryption: (localized("🔐 \(sender) activated end to end encryption"), .unimportant)
    case .roomTopic(let topic?):
      (localized("\(sender) changed the chat description to: '\(topic)'"), .unimportant)
    case .roomTopic(nil): (localized("\(sender) removed the chat description"), .unimportant)
    case .roomJoinRules(let rule):
      (joinRuleText(rule, sender: sender), .unimportant)
    case .roomHistoryVisibility(let visibility):
      (
        localized("\(sender) changed the history visibility to: \(historyText(visibility))"),
        .unimportant
      )
    case .roomGuestAccess: (localized("\(sender) changed the guest access rules"), .unimportant)
    case .roomPowerLevels: (localized("\(sender) changed the chat permissions"), .unimportant)
    case .roomName(nil), .roomCanonicalAlias, .roomPinnedEvents, .roomServerAcl: nil
    case .policyRuleRoom: (unknown("m.policy.rule.room"), .unknown)
    case .policyRuleServer: (unknown("m.policy.rule.server"), .unknown)
    case .policyRuleUser: (unknown("m.policy.rule.user"), .unknown)
    case .roomThirdPartyInvite: (unknown("m.room.third_party_invite"), .unknown)
    case .roomTombstone: (localized("This chat has been upgraded"), .always)
    case .spaceChild: (unknown("m.space.child"), .unknown)
    case .spaceParent: (unknown("m.space.parent"), .unknown)
    case .custom(let eventType): (unknown(eventType), .unknown)
    }
  }

  /// The Flutter app's line for an event it cannot show (`unknownEvent`).
  static func unknown(_ eventType: String) -> String { localized("Unknown event '\(eventType)'") }

  private static func joinRuleText(_ rule: JoinRule?, sender: String) -> String {
    let name: String? =
      switch rule {
      case .public: localized("Anyone can join")
      case .invite: localized("Invited users only")
      case .knock: localized("Anyone can ask to join")
      default: nil
      }
    guard let name else { return localized("\(sender) changed the join rules") }
    return localized("\(sender) changed the join rules to: \(name)")
  }

  private static func historyText(_ visibility: HistoryVisibility) -> String {
    switch visibility {
    case .invited: localized("From the invitation")
    case .joined: localized("From joining")
    case .shared: localized("Visible for all participants")
    default: localized("Visible for everyone")
    }
  }

  static func name(_ userId: String, _ profile: ProfileDetails) -> String {
    if case .ready(let displayName?, _, _, _, _) = profile, !displayName.isEmpty {
      return displayName
    }
    return userId
  }

  /// Why the SDK could not decrypt the message; only a Megolm message carries a cause.
  static func undecryptableReason(_ message: EncryptedMessage) -> UndecryptableReason {
    guard case .megolmV1AesSha2(_, let cause) = message else { return .unknown }
    return switch cause {
    case .sentBeforeWeJoined: .sentBeforeJoining
    case .withheldBySender: .withheld
    case .withheldForUnverifiedOrInsecureDevice: .withheldFromUnverifiedDevice
    case .verificationViolation, .unsignedDevice, .unknownDevice: .untrustedSender
    case .historicalMessageAndBackupIsDisabled: .historical
    case .historicalMessageAndDeviceIsUnverified: .historicalUnverified
    case .unknown, .malformed: .unknown
    }
  }

  private static func sendState(_ state: EventSendState?) -> TimelineMessage.SendState {
    switch state {
    case nil, .sent: .sent
    case .notSentYet: .sending
    case .sendingFailed(_, let isRecoverable):
      .failed(isRecoverable: isRecoverable)
    @unknown default: .sent
    }
  }

  static func sendFailure(_ state: EventSendState?) -> SendFailure? {
    guard case .sendingFailed(let error, let isRecoverable) = state else { return nil }
    return sendFailure(error, isRecoverable: isRecoverable)
  }

  static func sendFailure(_ error: QueueWedgeError, isRecoverable: Bool) -> SendFailure {
    switch error {
    case .insecureDevices(let devices): .insecureDevices(devices)
    case .identityViolations(let users): .identityChanged(users)
    case .crossVerificationRequired: .verifyThisDevice
    case .expiredAccessToken: .sessionExpired
    case .missingMediaContent, .invalidMimeType: .invalidMedia
    case .genericApiError(let message) where message.contains("M_TOO_LARGE"): .tooLong
    case .genericApiError(let message): isRecoverable ? .network : .server(message)
    }
  }

  static func date(_ timestamp: Timestamp) -> Date {
    Date(timeIntervalSince1970: TimeInterval(timestamp) / 1000)
  }
}

extension TimelineItemMapper {
  /// A thread of the room's thread list (`ThreadListService`).
  static func threadEntry(_ item: ThreadListItem) -> ThreadListEntry {
    let root = item.rootEvent
    let latest = item.latestEvent
    return ThreadListEntry(
      rootEventId: root.eventId, rootSenderName: name(root.sender, root.senderProfile),
      rootText: root.content.flatMap(line(of:)), date: date(root.timestamp),
      replyCount: Int(item.numReplies),
      latestSenderName: latest.map { name($0.sender, $0.senderProfile) },
      latestText: latest?.content.flatMap(line(of:)), latestDate: latest.map { date($0.timestamp) })
  }
}
