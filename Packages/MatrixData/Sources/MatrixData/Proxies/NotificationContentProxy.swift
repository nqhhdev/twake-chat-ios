import Domain
import Foundation
import MatrixRustSDK

public actor NotificationContentProxy: NotificationContentRepository {
  private let authentication: MatrixAuthenticationRepository
  private var pictured: (NotificationPictureCandidate, Client)?

  public init(authentication: MatrixAuthenticationRepository) {
    self.authentication = authentication
  }

  static let retryPauses: [Duration] = [.seconds(1), .seconds(2)]

  public func content(roomId: String, eventId: String) async -> NotificationOutcome {
    guard (try? await authentication.restoreSession()) != nil,
      let client = await authentication.clientProxy?.client,
      let notifications = try? await client.notificationClient(processSetup: .multipleProcesses)
    else { return .generic }
    let ownUserId = try? client.userId()
    var pauses = Self.retryPauses[...]
    while true {
      let status = try? await notifications.getNotification(roomId: roomId, eventId: eventId)
      guard Self.isWorthRetrying(status), let pause = pauses.popFirst(), !Task.isCancelled else {
        let outcome = Self.outcome(of: status, ownUserId: ownUserId, roomId: roomId)
        let shows = await showsInviteAvatars(client)
        pictured = Self.pictureCandidate(outcome, of: status).map { ($0, client) }
        return await Self.withAvatars(
          outcome, of: status, showsInviteAvatars: shows, client: client)
      }
      try? await Task.sleep(for: pause)
    }
  }

  public func picture(appLockIsOn: Bool?) async -> URLRequest? {
    guard let pictured else { return nil }
    let (candidate, client) = pictured
    let lastKnown = authentication.mediaPreviewCache.read()?.previews
    let source = await NotificationPictureLookup.source(
      of: candidate, appLockIsOn: appLockIsOn,
      previews: {
        let stored = try? await client.getMediaPreviewDisplayPolicy()
        return NotificationPictureLookup.previews(
          stored: stored.map(MediaPreviewProxy.previews), lastKnown: lastKnown)
      },
      ignoredUsers: { try? await client.ignoredUsers() })
    guard let source else { return nil }
    return ClientServerRequest.make(client: client, path: source.path, version: "v1")
  }

  private static func pictureCandidate(
    _ outcome: NotificationOutcome, of status: NotificationStatus?
  ) -> NotificationPictureCandidate? {
    guard case .show(let content) = outcome, case .event(let item)? = status,
      case .timeline = item.event,
      let source = NotificationPictureSource.choose(
        rawEvent: item.rawEvent, isRoomEncrypted: item.roomInfo.isEncrypted)
    else { return nil }
    return NotificationPictureCandidate(
      source: source, senderId: content.senderId,
      isPrivateRoom: TimelineProxy.isPrivate(item.roomInfo.joinRule))
  }

  private func showsInviteAvatars(_ client: Client) async -> Bool {
    Self.showsInviteAvatars(
      stored: try? await client.getInviteAvatarsDisplayPolicy(),
      lastKnown: authentication.mediaPreviewCache.read())
  }

  static func showsInviteAvatars(
    stored: InviteAvatars?, lastKnown: Domain.MediaPreviewConfig?
  ) -> Bool {
    switch stored {
    case .on: true
    case .off: false
    case nil: lastKnown?.showsInviteAvatars ?? Domain.MediaPreviewConfig.standard.showsInviteAvatars
    }
  }

  static func loadsAvatars(
    of event: NotificationEvent, showsInviteAvatars: Bool, availableMemory: Int
  ) -> Bool {
    if ProcessMemory.isLow(available: availableMemory) { return false }
    if case .invite = event { return showsInviteAvatars }
    return true
  }

  static let avatarSize: UInt64 = 96
  static let avatarTimeout: Duration = .seconds(3)

  private static func withAvatars(
    _ outcome: NotificationOutcome, of status: NotificationStatus?, showsInviteAvatars: Bool,
    client: Client
  ) async -> NotificationOutcome {
    guard case .show(var content) = outcome, case .event(let item)? = status,
      loadsAvatars(
        of: item.event, showsInviteAvatars: showsInviteAvatars,
        availableMemory: ProcessMemory.available())
    else {
      return outcome
    }
    let roomURL = content.isDirect ? nil : item.roomInfo.avatarUrl
    async let sender = avatar(item.senderInfo.avatarUrl, client: client)
    async let room = avatar(roomURL, client: client)
    content.senderAvatar = await sender
    content.roomAvatar = await room
    return .show(content)
  }

  private static func avatar(_ url: String?, client: Client) async -> Data? {
    guard let url, !url.isEmpty, let source = try? MediaSource.fromUrl(url: url) else {
      return nil
    }
    return try? await withTimeout(avatarTimeout) {
      try await client.getMediaThumbnail(
        mediaSource: source, width: avatarSize, height: avatarSize)
    }
  }

  static func isWorthRetrying(_ status: NotificationStatus?) -> Bool {
    switch status {
    case nil, .eventNotFound: return true
    case .eventFilteredOut, .eventRedacted: return false
    case .event(let item):
      guard case .timeline(let event) = item.event else { return false }
      if case .messageLike(.roomEncrypted)? = try? event.content() { return true }
      return false
    }
  }

  static func outcome(
    of status: NotificationStatus?, ownUserId: String? = nil, roomId: String = ""
  ) -> NotificationOutcome {
    guard let status else { return .generic }
    guard case .event(let item) = status else {
      return Self.outcome(withoutEvent: status) ?? .generic
    }
    let sender = item.senderInfo.displayName.flatMap { $0.isEmpty ? nil : $0 }
    switch item.event {
    case .invite(let senderId):
      return .show(
        Self.content(
          senderId: senderId, sender: sender ?? senderId, room: item.roomInfo.displayName,
          isDirect: item.roomInfo.isDirect, body: localized("Invited you to chat")))
    case .timeline(let event):
      let senderId = event.senderId()
      if Self.isOwn(senderId: senderId, ownUserId: ownUserId) { return .hide(.none) }
      if NotificationClearance.parsed(from: item.rawEvent) == .room { return .hide(.room) }
      guard case .messageLike(let content)? = try? event.content() else { return .generic }
      if Self.isSilent(content, rawEvent: item.rawEvent) {
        return .hide(Self.clearance(of: content, rawEvent: item.rawEvent))
      }
      guard let body = Self.body(of: content, rawEvent: item.rawEvent) else { return .generic }
      let ring = Self.ring(
        of: content, roomId: roomId, eventId: event.eventId(), roomName: item.roomInfo.displayName)
      return .show(
        Self.content(
          senderId: senderId, sender: sender ?? senderId, room: item.roomInfo.displayName,
          isDirect: item.roomInfo.isDirect, body: body,
          threadId: Self.threadId(item.threadId, rawEvent: item.rawEvent),
          isMessage: !Self.isCall(content), ring: ring))
    }
  }

  static func outcome(withoutEvent status: NotificationStatus) -> NotificationOutcome? {
    switch status {
    case .event: nil
    case .eventFilteredOut: .hide(.none)
    case .eventRedacted: .hide(.pushedEvent)
    case .eventNotFound: .generic
    }
  }

  static func clearance(of content: MessageLikeEventContent, rawEvent: String)
    -> NotificationClearance
  {
    guard case .roomRedaction(let redactedEventId, _) = content else {
      return NotificationClearance.parsed(from: rawEvent)
    }
    if let redactedEventId, !redactedEventId.isEmpty { return .event(redactedEventId) }
    let parsed = NotificationClearance.parsed(from: rawEvent)
    if case .event = parsed { return parsed }
    return .pushedEvent
  }

  static func isSilent(_ content: MessageLikeEventContent, rawEvent: String) -> Bool {
    switch content {
    case .reactionContent, .roomRedaction: true
    case .roomMessage: isEdit(rawEvent: rawEvent)
    default: false
    }
  }

  static func isEdit(rawEvent: String) -> Bool {
    relation(rawEvent: rawEvent)?["rel_type"] as? String == "m.replace"
  }

  static func isOwn(senderId: String, ownUserId: String?) -> Bool {
    guard let ownUserId, !ownUserId.isEmpty else { return false }
    return senderId == ownUserId
  }

  static func threadId(_ sdkThreadId: String?, rawEvent: String) -> String? {
    if let sdkThreadId, !sdkThreadId.isEmpty { return sdkThreadId }
    guard let relation = relation(rawEvent: rawEvent),
      relation["rel_type"] as? String == "m.thread",
      let root = relation["event_id"] as? String, !root.isEmpty
    else { return nil }
    return root
  }

  private static func relation(rawEvent: String) -> [String: Any]? {
    guard
      let event = try? JSONSerialization.jsonObject(with: Data(rawEvent.utf8)) as? [String: Any],
      let content = event["content"] as? [String: Any]
    else { return nil }
    return content["m.relates_to"] as? [String: Any]
  }

  static func content(
    senderId: String = "", sender: String, room: String, isDirect: Bool, body: String,
    threadId: String? = nil, isMessage: Bool = false, ring: CallRing? = nil
  ) -> NotificationContent {
    NotificationContent(
      title: isDirect ? sender : room, subtitle: isDirect ? "" : sender, body: body,
      senderId: senderId, senderName: sender, roomName: room, isDirect: isDirect,
      threadId: threadId, isMessage: isMessage, ring: ring)
  }

  static func isCall(_ content: MessageLikeEventContent) -> Bool {
    if case .rtcNotification = content { return true }
    return false
  }

  static func ring(
    of content: MessageLikeEventContent, roomId: String, eventId: String?, roomName: String
  ) -> CallRing? {
    guard case .rtcNotification(let type, let expirationTs, let intent) = content,
      type == .ring, let eventId, !eventId.isEmpty, !roomId.isEmpty
    else { return nil }
    return CallRing(
      roomId: roomId, eventId: eventId, roomName: roomName, isVoice: intent == .audio,
      expiresAt: Date(timeIntervalSince1970: TimeInterval(expirationTs) / 1000),
      isKindKnown: intent != nil)
  }

  static func body(of content: MessageLikeEventContent, rawEvent: String) -> String? {
    if case .roomMessage(let type, _) = content { return body(of: type, rawEvent: rawEvent) }
    return body(of: content)
  }

  static func body(of type: MessageType, rawEvent: String) -> String {
    if case .text = type, let meeting = MeetingCard.read(originalJSON: rawEvent) {
      return "📅 \(meeting.title)\n\(meeting.whenText())"
    }
    return body(of: type)
  }

  static func body(of content: MessageLikeEventContent) -> String? {
    switch content {
    case .roomMessage(let type, _): body(of: type)
    case .poll(let question): "📊 \(question)"
    case .sticker: localized("Sent a sticker")
    case .rtcNotification(let type, _, let intent):
      type == .notification
        ? localized("Started a call")
        : intent == .audio ? localized("Incoming voice call") : localized("Incoming video call")
    default: nil
    }
  }

  static func textBody(_ plain: String, html: String?, isEmote: Bool = false) -> String {
    let text = MatrixHTML.spoilerFreeText(of: html) ?? plain
    return isEmote ? "* \(text)" : text
  }

  static func body(of type: MessageType) -> String {
    let html = TimelineItemMapper.formattedHTML(type)
    return switch type {
    case .text(let content): textBody(content.body, html: html)
    case .emote(let content): textBody(content.body, html: html, isEmote: true)
    case .notice(let content): textBody(content.body, html: html)
    case .image: localized("📷 Photo")
    case .video: localized("🎥 Video")
    case .audio: localized("🎤 Audio")
    case .file(let content): "📎 \(content.filename)"
    case .gallery: localized("🖼️ Photos")
    case .location: localized("📍 Location")
    case .other(_, let body): body
    }
  }
}
