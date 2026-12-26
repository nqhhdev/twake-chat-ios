import Domain
import Foundation
import MatrixRustSDK
import os

extension TimelineProxy {
  func roomStateEvents() async -> [[String: Any]] {
    guard let opened,
      let request = ClientServerRequest.make(
        client: opened.client.client, path: "rooms/\(ClientServerRequest.encode(roomId))/state")
    else { return [] }
    let account = (try? opened.client.userId) ?? ""
    guard
      let state = await RoomStateStore.shared.read(
        accountId: account, roomId: roomId, request: request)
    else { return [] }
    await opened.client.meetingCards.keep(
      RoomMeetingState.read(events: state.events), roomId: roomId, order: state.order)
    return state.events
  }

  static func refreshMeetings(
    _ marks: [MeetingStateMark], client: ClientProxy, roomId: String
  ) async {
    guard
      let request = ClientServerRequest.make(
        client: client.client, path: "rooms/\(ClientServerRequest.encode(roomId))/state")
    else { return }
    await RoomStateStore.shared.refreshMeetings(
      marks, accountId: (try? client.userId) ?? "", roomId: roomId, request: request,
      cards: client.meetingCards)
  }

  public func botCommands() async -> [BotCommand] {
    let events = await roomStateEvents()
    guard !events.isEmpty else { return [] }
    var commands: [BotCommand] = []
    for command in RoomStateSnapshot.commandContents(in: events) {
      guard let member = try? await opened?.room.member(userId: command.bot),
        member.membership == .join
      else { continue }
      commands += BotCommand.commands(botUserId: command.bot, content: command.content)
    }
    return commands
  }

  public func gifsEnabled() async -> Bool? {
    await gifsEnabled(in: roomId)
  }

  public func gifsEnabled(in roomId: String) async -> Bool? {
    guard let client = await clientProxy()?.client,
      let room = try? client.getRoom(roomId: roomId)
    else { return gifRules.remembered(roomId) }
    if await room.isDirect() { return true }
    guard let answer = await askedGifsEnabled(client: client, roomId: roomId) else {
      return gifRules.remembered(roomId)
    }
    gifRules.remember(answer, roomId: roomId)
    return answer
  }

  public func rememberedGifRule() async -> Bool? {
    if let client = await clientProxy()?.client,
      let room = try? client.getRoom(roomId: roomId), await room.isDirect()
    {
      return true
    }
    return gifRules.remembered(roomId)
  }

  public func hasPrivateJoinRule() async -> Bool {
    guard let client = await clientProxy()?.client,
      let room = try? client.getRoom(roomId: roomId),
      let info = try? await room.roomInfo()
    else { return false }
    return Self.isPrivate(info.joinRule)
  }

  static func isPrivate(_ rule: JoinRule?) -> Bool {
    switch rule {
    case .invite, .knock, .restricted, .knockRestricted: true
    default: false
    }
  }

  private func askedGifsEnabled(client: Client, roomId: String) async -> Bool? {
    let encoded = ClientServerRequest.encode(roomId)
    guard
      var request = ClientServerRequest.make(
        client: client, path: "rooms/\(encoded)/state/\(Self.gifsStateType)/")
    else { return nil }
    request.cachePolicy = .reloadIgnoringLocalCacheData
    guard let (status, data) = await ClientServerRequest.answer(request) else { return nil }
    return Self.gifsEnabled(status: status, data: data)
  }

  static func gifsEnabled(status: Int, data: Data) -> Bool? {
    if status == 404 { return true }
    guard status == 200,
      let content = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return nil }
    return gifsEnabled(content)
  }

  public func gifRuleChanges() async -> AsyncStream<Void> {
    guard let client = await clientProxy(), let userId = try? client.userId else {
      return AsyncStream { $0.finish() }
    }
    return GifRuleSignals.merging(
      changes: await GifRuleFeed.shared.changes(accountId: userId, roomId: roomId),
      reconnections: await client.reconnections())
  }

  func watchRoomState(
    _ room: Room, client: ClientProxy, userId: String?, pinned: PinnedFeed
  ) async {
    let roomId = roomId
    let openedId = opened?.objects.id
    let (changes, changesContinuation) = AsyncStream<Void>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    let listener = RoomStateListener(
      invalidate: {
        guard let userId else { return }
        Task { await RoomStateStore.shared.invalidate(accountId: userId, roomId: roomId) }
      }, changes: changesContinuation, pinned: pinned)
    let handle = room.subscribeToRoomInfoUpdates(listener: listener)
    let objects = SyncBoundObjects(entries: handle, objects: [room])
    guard await client.keepWhileSyncing(objects) else {
      await objects.cancelEntries()
      changesContinuation.finish()
      pinned.finish()
      return
    }
    if let info = try? await room.roomInfo() { listener.seed(info) }
    guard opened?.objects.id == openedId else {
      changesContinuation.finish()
      pinned.finish()
      await client.release(objects.id)
      return
    }
    roomFeed = RoomFeed(
      objects: objects, changes: changes, changesContinuation: changesContinuation, pinned: pinned)
  }

  func follow(_ feed: RoomFeed) {
    roomFeed = feed
  }

  public func roomChanges() async -> AsyncStream<Void> {
    roomFeed?.changes ?? AsyncStream { $0.finish() }
  }

  static let gifsStateType = ChannelSettings.gifsStateType

  static func gifsEnabled(_ content: [String: Any]) -> Bool {
    (content["enabled"] as? Bool) != false
  }

  public func threads() async -> [ThreadListEntry] {
    guard let room = opened?.room else { return [] }
    let service = room.threadListService()
    do {
      try await service.paginate()
    } catch {
      DebugLog.failure("threadList", error)
      return []
    }
    return service.items().map(TimelineItemMapper.threadEntry)
      .sorted { $0.latestDate > $1.latestDate }
  }

  public func editHistory(of eventId: String) async -> [MessageVersion]? {
    guard let opened else { return nil }
    guard (try? await opened.room.latestEncryptionState()) == .notEncrypted else {
      return await EncryptedEditHistory.versions(
        of: eventId, roomId: roomId, room: opened.room, client: opened.client.client)
    }
    let room = ClientServerRequest.encode(roomId)
    let event = ClientServerRequest.encode(eventId)
    let client = opened.client.client
    async let original = Self.data(
      ClientServerRequest.make(client: client, path: "rooms/\(room)/event/\(event)"))
    async let relations = Self.data(
      ClientServerRequest.make(
        client: client, path: "rooms/\(room)/relations/\(event)/m.replace?limit=50", version: "v1"))
    return MessageVersion.versions(original: await original, relations: await relations)
  }

  static func data(_ request: URLRequest?) async -> Data? {
    guard let request, let (data, response) = try? await URLSession.shared.data(for: request),
      (response as? HTTPURLResponse)?.statusCode == 200
    else { return nil }
    return data
  }
}

struct RoomFeed {
  let objects: SyncBoundObjects?
  let changes: AsyncStream<Void>
  let changesContinuation: AsyncStream<Void>.Continuation
  let pinned: PinnedFeed

  func finish() {
    changesContinuation.finish()
    pinned.finish()
  }
}

private final class RoomStateListener: RoomInfoListener, Sendable {
  private struct Seen {
    var state: String?
    var chat: [String]?
    var pinned: [String]?
  }

  private let invalidate: @Sendable () -> Void
  private let changes: AsyncStream<Void>.Continuation
  private let pinned: PinnedFeed
  private let seen = OSAllocatedUnfairLock(initialState: Seen())

  init(
    invalidate: @escaping @Sendable () -> Void, changes: AsyncStream<Void>.Continuation,
    pinned: PinnedFeed
  ) {
    self.invalidate = invalidate
    self.changes = changes
    self.pinned = pinned
  }

  func seed(_ info: RoomInfo) {
    let state = Self.stateStamp(info)
    let chat = Self.chatStamp(info)
    let ids = info.pinnedEventIds
    seen.withLock { current in
      guard current.chat == nil else { return }
      current = Seen(state: state, chat: chat, pinned: ids)
      pinned.pin(ids)
    }
  }

  func call(roomInfo: RoomInfo) {
    let state = Self.stateStamp(roomInfo)
    let chat = Self.chatStamp(roomInfo)
    let ids = roomInfo.pinnedEventIds
    let stateChanged = seen.withLock { current -> Bool in
      let stateChanged = current.state != nil && current.state != state
      if current.chat != chat { changes.yield() }
      if current.pinned != ids { pinned.pin(ids) }
      current = Seen(state: state, chat: chat, pinned: ids)
      return stateChanged
    }
    if stateChanged { invalidate() }
  }

  private static func chatStamp(_ info: RoomInfo) -> [String] {
    let levels = info.powerLevels
    return [
      info.displayName ?? "",
      info.avatarUrl ?? "",
      String(info.isDirect),
      String(describing: info.membership),
      String(describing: info.encryptionState),
      String(info.joinedMembersCount),
      info.heroes.map(\.userId).joined(separator: ","),
      info.successorRoom?.roomId ?? "",
      String(describing: levels?.canOwnUserSendMessage(message: .roomMessage)),
      String(describing: levels?.canOwnUserRedactOther()),
      String(describing: levels?.canOwnUserTriggerRoomNotification()),
      String(describing: levels?.canOwnUserPinUnpin()),
      String(describing: levels.map { $0.values().eventsDefault >= 50 }),
    ]
  }

  private static func stateStamp(_ info: RoomInfo) -> String {
    [
      info.rawName ?? "",
      info.topic ?? "",
      info.avatarUrl ?? "",
      info.canonicalAlias ?? "",
      info.alternativeAliases.sorted().joined(separator: ","),
      info.roomVersion ?? "",
      info.isDirect ? "d" : "g",
      String(describing: info.membership),
      String(describing: info.encryptionState),
      String(describing: info.joinRule),
      String(describing: info.historyVisibility),
      info.isPublic.map { $0 ? "pub" : "priv" } ?? "",
    ].joined(separator: "\u{1e}")
  }
}
