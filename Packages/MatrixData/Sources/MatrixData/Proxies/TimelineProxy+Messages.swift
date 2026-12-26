import Domain
import Foundation
import MatrixRustSDK

extension TimelineProxy {
  public func reply(text: String, to eventId: String) async throws(TimelineError) {
    try await requireEncryption()
    let timeline = try openedTimeline()
    do {
      _ = try await timeline.sendReply(
        msg: Self.content(text, emotes: knownEmotes), eventId: eventId)
    } catch {
      throw Self.failure("reply", error)
    }
  }

  public func edit(eventId: String, content: EditedMessage) async throws(TimelineError) {
    try await requireEncryption()
    let timeline = try await eventTimeline(holding: eventId)
    do {
      try await timeline.edit(
        eventOrTransactionId: .eventId(eventId: eventId),
        newContent: Self.editedContent(content, emotes: knownEmotes))
    } catch {
      throw Self.failure("edit", error)
    }
  }

  private static func editedContent(_ edited: EditedMessage, emotes: [String: String])
    -> EditedContent
  {
    switch EditContent.make(edited, emotes: emotes) {
    case .message(let text, let isEmote):
      return .roomMessage(content: content(text, isEmote: isEmote, emotes: emotes))
    case .caption(let caption):
      let mentions =
        caption.userIds.isEmpty && !caption.mentionsRoom
        ? nil : Mentions(userIds: caption.userIds, room: caption.mentionsRoom)
      return .mediaCaption(
        caption: caption.text,
        formattedCaption: caption.html.map { FormattedBody(format: .html, body: $0) },
        mentions: mentions)
    }
  }

  public func redact(eventId: String) async throws(TimelineError) {
    let timeline = try await eventTimeline(holding: eventId)
    do {
      try await timeline.redactEvent(eventOrTransactionId: .eventId(eventId: eventId), reason: nil)
    } catch {
      throw Self.failure("redact", error)
    }
  }

  public func toggleReaction(_ key: String, on eventId: String) async throws(TimelineError) {
    try await requireEncryption()
    let timeline = try await eventTimeline(holding: eventId)
    do {
      _ = try await timeline.toggleReaction(itemId: .eventId(eventId: eventId), key: key)
    } catch {
      throw Self.failure("toggleReaction", error)
    }
  }

  public func setPinned(_ pinned: Bool, eventId: String) async throws(TimelineError) {
    let server: PinnedServer
    if let pinnedServer {
      server = pinnedServer
    } else {
      server = try livePinnedServer()
    }
    let feed = roomFeed?.pinned
    let result = await PinnedWrites.shared.run(
      account: server.accountId, room: roomId, limit: server.limit,
      expired: Result<Void, TimelineError>.failure(.requestFailed)
    ) { () -> Result<Void, TimelineError> in
      guard let current = await server.read() else { return .failure(.requestFailed) }
      let next = PinnedIds.changing(current, eventId: eventId, isPinned: pinned)
      if next != current {
        do throws(TimelineError) {
          try await server.write(next)
        } catch {
          return .failure(error)
        }
      }
      if !Task.isCancelled { feed?.wrote(next) }
      return .success(())
    }
    if case .failure(let error) = result { throw error }
  }

  func substitute(pinnedServer: PinnedServer) {
    self.pinnedServer = pinnedServer
  }

  private func livePinnedServer() throws(TimelineError) -> PinnedServer {
    let state = try openedState()
    let client = state.client
    let room = state.room
    let roomId = roomId
    return PinnedServer(
      accountId: (try? client.userId) ?? "",
      read: { await Self.serverPins(client: client.client, roomId: roomId) },
      write: { (ids: [String]) async throws(TimelineError) -> Void in
        guard let content = PinnedIds.content(ids) else { throw .requestFailed }
        do {
          _ = try await room.sendStateEventRaw(
            eventType: PinnedIds.stateType, stateKey: "", content: content)
        } catch {
          throw Self.failure("setPinned", error)
        }
      })
  }

  public func forwardContent(eventId: String) async throws(TimelineError) -> ForwardContent {
    let timeline = try await eventTimeline(holding: eventId)
    do {
      let event = try await timeline.getEventTimelineItemByEventId(eventId: eventId)
      let info = event.lazyProvider.debugInfo()
      guard
        let content = ForwardPayload.content(
          originalJSON: info.originalJson, latestEditJSON: info.latestEditJson)
      else { throw TimelineError.requestFailed }
      return content
    } catch {
      throw Self.failure("forwardContent", error)
    }
  }

  public func forward(_ content: ForwardContent, to roomId: String) async throws(TimelineError) {
    guard let client = await clientProxy()?.client,
      let target = try? client.getRoom(roomId: roomId)
    else { throw .roomNotFound }
    try await requireEncryption(of: target)
    do {
      _ = try await target.sendRaw(
        eventType: content.eventType, content: String(decoding: content.json, as: UTF8.self))
    } catch {
      throw Self.failure("forward", error)
    }
  }

  public func loadDraft() async -> String? {
    guard let draft = try? await opened?.room.loadComposerDraft(threadRoot: threadRoot) else {
      return nil
    }
    return draft.plainText.isEmpty ? nil : draft.plainText
  }

  public func saveDraft(_ text: String) async {
    guard let opened else { return }
    let room = opened.room
    let isEmpty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    if let threadRoot {
      threadDrafts.record(
        ThreadDraft(roomId: roomId, threadRoot: threadRoot), isSaved: !isEmpty)
    }
    let drafts = threadRoot == nil ? opened.client.drafts : nil
    drafts?.store(isEmpty ? nil : text, in: roomId)
    do {
      if isEmpty {
        try await room.clearComposerDraft(threadRoot: threadRoot)
      } else {
        try await room.saveComposerDraft(
          draft: ComposerDraft(
            plainText: text, htmlText: nil, draftType: .newMessage, attachments: []),
          threadRoot: threadRoot)
      }
    } catch {
      drafts?.forget(roomId)
    }
  }

  public func retrySend(transactionId: String) async {
    guard let opened else { return }
    if !opened.room.isSendQueueEnabled() { opened.room.enableSendQueue(enable: true) }
    try? await opened.sendHandles.handle(of: transactionId)?.tryResend()
  }

  public func resolve(transactionId: String, action: SendResolution) async throws(TimelineError) {
    let opened = try openedState()
    guard let handle = opened.sendHandles.handle(of: transactionId) else {
      throw .requestFailed
    }
    do {
      switch action {
      case .withdrawVerification(let userIds):
        try await opened.room.withdrawVerificationAndResend(userIds: userIds, sendHandle: handle)
      case .trustDevices(let devices):
        try await opened.room.ignoreDeviceTrustAndResend(devices: devices, sendHandle: handle)
      }
    } catch {
      throw Self.failure("resolveSendFailure", error)
    }
    if !opened.room.isSendQueueEnabled() { opened.room.enableSendQueue(enable: true) }
  }

  public func discardUnsent(transactionId: String) async throws(TimelineError) {
    let timeline = try openedTimeline()
    do {
      try await timeline.redactEvent(
        eventOrTransactionId: .transactionId(transactionId: transactionId), reason: nil)
    } catch {
      throw Self.failure("discardUnsent", error)
    }
  }

  public func report(eventId: String, reason: String?) async throws(TimelineError) {
    let room = try openedState().room
    do { try await room.reportContent(eventId: eventId, reason: reason) } catch {
      throw Self.failure("report", error)
    }
  }

  public func ignore(userId: String) async throws(TimelineError) {
    let client = try openedState().client
    do { try await client.client.ignoreUser(userId: userId) } catch {
      throw Self.failure("ignore", error)
    }
  }

  static func content(_ text: String, isEmote: Bool = false, emotes: [String: String] = [:])
    -> RoomMessageEventContentWithoutRelation
  {
    let content: RoomMessageEventContentWithoutRelation
    if let spoiler = RichMarkdown.content(text, emotes: emotes) {
      content =
        isEmote
        ? messageEventContentFromHtmlAsEmote(body: spoiler.body, htmlBody: spoiler.html)
        : messageEventContentFromHtml(body: spoiler.body, htmlBody: spoiler.html)
    } else {
      content =
        isEmote
        ? messageEventContentFromMarkdownAsEmote(md: text)
        : messageEventContentFromMarkdown(md: text)
    }
    let userIds = mentionedUserIds(in: text)
    let room = mentionsRoom(text)
    return userIds.isEmpty && !room
      ? content : content.withMentions(mentions: Mentions(userIds: userIds, room: room))
  }

  static func mentionsRoom(_ text: String) -> Bool {
    text.contains(/(^|\s)@room\b/)
  }

  static func mentionedUserIds(in text: String) -> [String] {
    var ids: [String] = []
    for match in text.matches(of: /https:\/\/matrix\.to\/#\/(@[^)\s\/?]+)/) {
      let id = String(match.output.1)
      if !ids.contains(id) { ids.append(id) }
    }
    return ids
  }
}
