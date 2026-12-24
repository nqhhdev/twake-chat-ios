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
    return await RoomStateStore.shared.events(accountId: account, roomId: roomId, request: request)
      .events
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
      states: syncStates.states())
  }

  func watchRoomState(_ room: Room, userId: String?) {
    roomInfoHandle?.cancel()
    guard let userId else {
      roomInfoHandle = nil
      roomInfoListener = nil
      return
    }
    let roomId = roomId
    let listener = RoomStateListener {
      Task { await RoomStateStore.shared.invalidate(accountId: userId, roomId: roomId) }
    }
    roomInfoListener = listener
    roomInfoHandle = room.subscribeToRoomInfoUpdates(listener: listener)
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

private final class RoomStateListener: RoomInfoListener, Sendable {
  private let onChange: @Sendable () -> Void
  private let seen = OSAllocatedUnfairLock<String?>(initialState: nil)

  init(onChange: @escaping @Sendable () -> Void) {
    self.onChange = onChange
  }

  func call(roomInfo: RoomInfo) {
    let next = Self.stamp(roomInfo)
    let changed = seen.withLock { current -> Bool in
      let changed = current != nil && current != next
      current = next
      return changed
    }
    if changed { onChange() }
  }

  private static func stamp(_ info: RoomInfo) -> String {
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
