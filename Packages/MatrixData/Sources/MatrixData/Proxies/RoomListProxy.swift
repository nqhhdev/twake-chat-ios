import Domain
import Foundation
import MatrixRustSDK

/// `RoomListRepository` on the SDK room list service (ADR 0006). It starts sync on the signed-in client, subscribes to
/// all rooms with the dynamic adapters filtered to joined rooms, applies each `RoomListEntriesUpdate` to its list and
/// publishes the list as Domain `RoomSummary` values, in the SDK's order (most recent activity first). Only the rooms an
/// update carries are mapped again. Nothing here logs: the summaries hold message content (ADR 0009).
public actor RoomListProxy: RoomListRepository {
  static let pageSize = UInt32(RoomListPage.size)
  static let mappingWidth = 8

  let clientProxy: @Sendable () async -> ClientProxy?
  let mustEncrypt: MustEncryptRooms
  private let sharing: ActivitySharingStore
  private var substituteRoom: (any ActivityRoom)?
  private let leaving: RoomLeaving
  let index: MessageIndex?
  private var subscription: Subscription?
  private var pages: (any RoomListPaging)?

  /// - Parameter authentication: Gives the signed-in client; the room list starts only after login or restore.
  public init(authentication: MatrixAuthenticationRepository, index: MessageIndex? = nil) {
    clientProxy = { await authentication.clientProxy }
    mustEncrypt = authentication.mustEncryptRooms
    sharing = authentication.activitySharing
    leaving = RoomLeaving(authentication: authentication)
    self.index = index
  }

  public func start() async throws(Domain.RoomListError) -> AsyncStream<[RoomSummary]> {
    await stop()
    guard let client = await clientProxy() else { throw .notSignedIn }
    let roomList: RoomList
    let service: RoomListService
    do {
      service = try await client.startSync()
      roomList = try await service.allRooms()
    } catch {
      throw .syncUnavailable
    }
    let (rooms, roomsContinuation) = AsyncStream<[RoomSummary]>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    let (typingRooms, typingContinuation) = AsyncStream<[String: [String]]>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    let (updates, updatesContinuation) = AsyncStream<RoomListEvent>.makeStream()
    // The listeners are called on SDK threads and mapping awaits each room's latest event, so updates and typing are
    // queued and applied in order by one task. The task keeps the client alive until it ends, so no SDK room it holds
    // outlives the client; it cancels the typing subscriptions before it ends.
    let applying = Task { [client, service, index] in
      var summaries: [RoomSummary] = []
      var askedPreviews: Set<String> = []
      var typing = RoomListTyping(client: client, events: updatesContinuation)
      var output = RoomListOutput(rooms: roomsContinuation, typing: typingContinuation)
      let spaceService = await client.client.spaceService()
      let spaceHandle = await spaceService.subscribeToSpaceFilters(
        listener: SpaceFiltersListener(updatesContinuation))
      updatesContinuation.yield(.spaces)
      var spaceTree: [String: [String]] = [:]
      for await event in updates {
        guard !Task.isCancelled else { continue }
        switch event {
        case .entries(let batch):
          let listed = summaries.map(\.id)
          for update in batch {
            await ListDiff(update)
              .map(atMost: Self.mappingWidth) { await RoomSummaryMapper.summary(for: $0) }
              .apply(to: &summaries)
          }
          typing.follow(summaries)
          output.publish(typing: typing.rows)
          await index?.purgeLeft(among: Array(Set(listed).subtracting(summaries.map(\.id))))
          // The list syncs one event per room. When that event is nothing a row can show (a reaction, an edit, a
          // room event), the row stayed blank until the chat was opened. A room subscription syncs more of its
          // timeline, from which the SDK finds and stores the latest message (Element X subscribes to the rooms
          // on screen for the same reason).
          let missing = Self.roomsMissingPreview(in: summaries, alreadyAsked: askedPreviews)
          if !missing.isEmpty {
            askedPreviews.formUnion(missing)
            try? await service.resetAndAddRoomSubscriptions(roomIds: Array(askedPreviews))
          }
        case .typing(let roomId, let names):
          typing.rows.apply(names, in: roomId)
          output.publish(typing: typing.rows)
          continue
        case .spaces:
          spaceTree = SpaceGraph.descendants(
            await spaceService.spaceFilters().map {
              SpaceNode(id: $0.spaceRoom.roomId, children: $0.descendants)
            })
        }
        output.publish(rooms: Self.withSpaces(spaceTree, summaries))
      }
      spaceHandle.cancel()
      typing.stopAll()
      output.finish()
      withExtendedLifetime(client) {}
    }
    let result = roomList.entriesWithDynamicAdapters(
      pageSize: Self.pageSize, listener: EntriesListener(updatesContinuation))
    let controller = result.controller()
    _ = controller.setFilter(kind: .nonLeft)
    let entries = result.entriesStream()
    // The client keeps the SDK list, controller and handle and releases them when sync stops, on logout before the
    // client signs out: freed after the client, they abort the process.
    // `result` is kept too, as Element X keeps it: it owns the entries task and the list it borrows.
    let objects = SyncBoundObjects(entries: entries, objects: [roomList, controller, result])
    let kept = await client.keepWhileSyncing(objects)
    guard kept else {
      await objects.cancelEntries()
      updatesContinuation.finish()
      applying.cancel()
      throw .syncUnavailable
    }
    subscription = Subscription(
      client: client, kept: objects.id, updates: updatesContinuation, applying: applying,
      typing: typingRooms)
    follow(pages: controller)
    roomsContinuation.onTermination = { _ in updatesContinuation.finish() }
    return rooms
  }

  static func withSpaces(_ tree: [String: [String]], _ rooms: [RoomSummary]) -> [RoomSummary] {
    rooms.map { room in
      guard room.isSpace else { return room }
      var room = room
      room.spaceDescendantIds = tree[room.id] ?? []
      return room
    }
  }

  /// The most rooms asked for a preview in one pass and over the life of a list, so an account full of empty rooms
  /// does not subscribe to all of them.
  static let previewBatch = 20
  static let previewLimit = 200

  /// The joined chats whose row has no message to show and that were not asked for yet, in list order.
  static func roomsMissingPreview(in rooms: [RoomSummary], alreadyAsked: Set<String>) -> [String] {
    let room = max(0, min(previewBatch, previewLimit - alreadyAsked.count))
    return Array(
      rooms.lazy
        .filter { !$0.isInvite && !$0.isArchived && !$0.isSpace }
        .filter { $0.lastMessageText == nil && $0.lastMessageKind == nil }
        .map(\.id)
        .filter { !alreadyAsked.contains($0) }
        .prefix(room))
  }

  public func accept(roomId: String) async throws(Domain.RoomListError) {
    guard let room = try? await clientProxy()?.client.getRoom(roomId: roomId) else {
      throw .requestFailed
    }
    do { try await room.join() } catch { throw .requestFailed }
  }

  func substitute(room: any ActivityRoom) {
    substituteRoom = room
  }

  public func setUnread(_ unread: Bool, roomId: String) async throws(Domain.RoomListError) {
    let room: any ActivityRoom
    if let substituteRoom { room = substituteRoom } else { room = try await self.room(roomId) }
    do {
      if unread {
        try await room.setUnreadFlag(newValue: true)
      } else {
        try await sharing.markRead(room)
        try await room.setUnreadFlag(newValue: false)
      }
    } catch {
      throw .requestFailed
    }
  }

  public func setFavourite(_ favourite: Bool, roomId: String) async throws(Domain.RoomListError) {
    let room = try await room(roomId)
    do { try await room.setIsFavourite(isFavourite: favourite, tagOrder: nil) } catch {
      throw .requestFailed
    }
  }

  public func setLowPriority(_ lowPriority: Bool, roomId: String) async throws(Domain.RoomListError)
  {
    let room = try await room(roomId)
    do { try await room.setIsLowPriority(isLowPriority: lowPriority, tagOrder: nil) } catch {
      DebugLog.failure("setIsLowPriority", error)
      throw .requestFailed
    }
  }

  public func setMuted(_ muted: Bool, roomId: String) async throws(Domain.RoomListError) {
    guard let client = await clientProxy()?.client else { throw .requestFailed }
    let settings = await client.getNotificationSettings()
    do {
      if muted {
        try await settings.setRoomNotificationMode(roomId: roomId, mode: .mute)
      } else {
        try await settings.restoreDefaultRoomNotificationMode(roomId: roomId)
      }
    } catch {
      throw .requestFailed
    }
  }

  public func leave(roomId: String) async throws(Domain.RoomListError) {
    let room = try await room(roomId)
    let info = try? await room.roomInfo()
    do { try await leaving.leave(room) } catch { throw .requestFailed }
    mustEncrypt.remove(roomId)
    await index?.removeRoom(roomId)
    guard let client = await clientProxy()?.client else { return }
    await ArchiveAccountData.archive(room, info: info, client: client)
  }

  public func leaveStanding(roomId: String) async -> LeaveStanding? {
    await leaving.standing(roomId: roomId)
  }

  public func unsentInRooms(_ roomIds: [String]) async -> [String: LeaveUnsent]? {
    await leaving.unsent(in: roomIds)
  }

  public func scheduledCounts(in roomIds: [String]) async -> [String: Int]? {
    await leaving.scheduledCounts(in: roomIds)
  }

  /// Adds the room to the account data archive, or with `nil` drops it.
  func updateArchive(roomId: String, with entry: ArchivedRoomEntry?) async {
    guard let client = await clientProxy()?.client else { return }
    await ArchiveAccountData.update(client: client, roomId: roomId, with: entry)
  }

  private func room(_ roomId: String) async throws(Domain.RoomListError) -> Room {
    guard let room = try? await clientProxy()?.client.getRoom(roomId: roomId) else {
      throw .requestFailed
    }
    return room
  }

  public func typing() async -> AsyncStream<[String: [String]]> {
    subscription?.typing ?? AsyncStream { $0.finish() }
  }

  func follow(pages controller: (any RoomListPaging)?) {
    pages = controller
  }

  public func loadMore() async {
    pages?.addOnePage()
  }

  public func rooms(matching scope: RoomListScope) async -> AsyncStream<[RoomSummary]> {
    let (rooms, roomsContinuation) = AsyncStream<[RoomSummary]>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    guard let client = await clientProxy(),
      let list = try? await client.startSync().allRooms()
    else {
      roomsContinuation.finish()
      return rooms
    }
    let (updates, updatesContinuation) = AsyncStream<RoomListEvent>.makeStream()
    let result = list.entriesWithDynamicAdapters(
      pageSize: Self.pageSize, listener: EntriesListener(updatesContinuation))
    let controller = result.controller()
    _ = controller.setFilter(kind: Self.filter(scope))
    var objects = SyncBoundObjects(
      entries: result.entriesStream(), objects: [list, controller, result])
    objects.onCancel = { updatesContinuation.finish() }
    guard await client.keepWhileSyncing(objects) else {
      await objects.cancelEntries()
      roomsContinuation.finish()
      return rooms
    }
    let applying = Task { [client] in
      var summaries: [RoomSummary] = []
      for await event in updates {
        guard !Task.isCancelled, case .entries(let batch) = event else { continue }
        for update in batch {
          await ListDiff(update)
            .map(atMost: Self.mappingWidth) { await RoomSummaryMapper.summary(for: $0) }
            .apply(to: &summaries)
        }
        roomsContinuation.yield(summaries)
      }
      roomsContinuation.finish()
      withExtendedLifetime(client) {}
    }
    let id = objects.id
    roomsContinuation.onTermination = { _ in
      updatesContinuation.finish()
      applying.cancel()
      Task { await client.release(id) }
    }
    return rooms
  }

  static func filter(_ scope: RoomListScope) -> RoomListEntriesDynamicFilterKind {
    switch scope {
    case .named(let query): nameFilter(query)
    case .unread: .all(filters: [.nonLeft, .readReceipts(expect: .messages)])
    case .favourites: .all(filters: [.nonLeft, .favourite])
    }
  }

  static func nameFilter(_ query: String) -> RoomListEntriesDynamicFilterKind {
    switch NamePatterns(query) {
    case .any(let variants):
      .all(filters: [
        .nonLeft, .any(filters: variants.map { .normalizedMatchRoomName(pattern: $0) }),
      ])
    case .all(let segments):
      .all(filters: [.nonLeft] + segments.map { .normalizedMatchRoomName(pattern: $0) })
    }
  }

  public func summary(roomId: String) async -> RoomSummary? {
    guard let room = try? await clientProxy()?.client.getRoom(roomId: roomId),
      room.membership() == .joined || room.membership() == .invited
    else { return nil }
    return await RoomSummaryMapper.summary(for: room)
  }

  public func stay(roomId: String) async -> RoomStay? {
    guard let room = try? await clientProxy()?.client.getRoom(roomId: roomId) else { return nil }
    return switch room.membership() {
    case .invited: .invited
    case .joined: .joined
    case .left, .banned: .gone
    case .knocked: .gone
    }
  }

  public func retryDecryption(roomIds: [String]) async {
    guard let client = await clientProxy()?.client else { return }
    for roomId in roomIds.prefix(Self.previewBatch) {
      guard let room = try? client.getRoom(roomId: roomId),
        let timeline = try? await room.timeline()
      else { continue }
      timeline.retryDecryption(sessionIds: [])
    }
  }

  public func decline(roomId: String) async throws(Domain.RoomListError) {
    guard let room = try? await clientProxy()?.client.getRoom(roomId: roomId) else {
      throw .requestFailed
    }
    do { try await room.leave() } catch { throw .requestFailed }
    mustEncrypt.remove(roomId)
    await index?.removeRoom(roomId)
  }

  /// Stops following the room list and releases the SDK list. Sync keeps running: a chat opened over the chat list
  /// lives on it, and only sign-out stops it. Safe after logout and when not started.
  public func stop() async {
    guard let subscription else { return }
    self.subscription = nil
    follow(pages: nil)
    subscription.updates.finish()
    subscription.applying.cancel()
    await subscription.client.release(subscription.kept)
  }

  /// What a started room list holds; the SDK list, its controller and the entries `TaskHandle` are kept by the client
  /// while sync runs (`ClientProxy.keepWhileSyncing`). Only their id is held here: a room list freed after its client
  /// aborts the process, and `stop()` may come after logout.
  private struct Subscription {
    let client: ClientProxy
    let kept: UUID
    let updates: AsyncStream<RoomListEvent>.Continuation
    let applying: Task<Void, Never>
    let typing: AsyncStream<[String: [String]]>
  }
}

protocol RoomListPaging: Sendable {
  func addOnePage()
}

extension RoomListDynamicEntriesController: RoomListPaging {}

/// What the room list applies, in the order it arrives: the SDK's list updates and who types in a room.
enum RoomListEvent {
  case entries([RoomListEntriesUpdate])
  case typing(roomId: String, names: [String])
  case spaces
}

extension OrderedFeed where Payload == [String] {
  static func typing(
    roomId: String, excluding ownUserId: String?, names: MemberNames,
    events: AsyncStream<RoomListEvent>.Continuation
  ) -> OrderedFeed {
    typing(excluding: ownUserId, names: names) {
      events.yield(.typing(roomId: roomId, names: $0))
    }
  }
}

struct TypingRows {
  private var names: [String: [String]] = [:]

  mutating func start(_ roomId: String) {
    names[roomId] = []
  }

  mutating func drop(_ roomId: String) {
    names[roomId] = nil
  }

  mutating func apply(_ typing: [String], in roomId: String) {
    guard names[roomId] != nil else { return }
    names[roomId] = typing
  }

  subscript(roomId: String) -> [String] {
    names[roomId] ?? []
  }

  var typing: [String: [String]] {
    names.filter { !$0.value.isEmpty }
  }
}

struct RoomListOutput {
  let rooms: AsyncStream<[RoomSummary]>.Continuation
  let typing: AsyncStream<[String: [String]]>.Continuation
  private var publishedTyping: [String: [String]] = [:]

  init(
    rooms: AsyncStream<[RoomSummary]>.Continuation,
    typing: AsyncStream<[String: [String]]>.Continuation
  ) {
    self.rooms = rooms
    self.typing = typing
  }

  func publish(rooms list: [RoomSummary]) {
    rooms.yield(list)
  }

  mutating func publish(typing rows: TypingRows) {
    let now = rows.typing
    guard now != publishedTyping else { return }
    publishedTyping = now
    typing.yield(now)
  }

  func finish() {
    rooms.finish()
    typing.finish()
  }
}

/// Who types in each joined room of the list, for its row (Flutter `chat_list_item_title.dart`, web `RoomList.tsx`).
/// The room list's sliding sync carries typing for every room in the list. One subscription per joined room; a room
/// that leaves the list is dropped. Names are the members' display names, or their ids.
struct RoomListTyping {
  let client: ClientProxy
  let events: AsyncStream<RoomListEvent>.Continuation
  private var followed: [String: (handle: TaskHandle, feed: OrderedFeed<[String]>)] = [:]
  /// The people typing in each room, other than the user.
  var rows = TypingRows()

  init(client: ClientProxy, events: AsyncStream<RoomListEvent>.Continuation) {
    self.client = client
    self.events = events
  }

  /// Subscribes to typing in the joined rooms of `rooms` not followed yet, and stops following the others.
  mutating func follow(_ rooms: [RoomSummary]) {
    let wanted = Set(
      rooms.filter { !$0.isSpace && !$0.isInvite && !$0.isArchived }.map(\.id))
    for id in followed.keys where !wanted.contains(id) {
      unfollow(id)
    }
    let ownUserId = try? client.userId
    for id in wanted where followed[id] == nil {
      guard let room = try? client.client.getRoom(roomId: id) else { continue }
      let feed = OrderedFeed.typing(
        roomId: id, excluding: ownUserId, names: MemberNames(room: room, keeping: client),
        events: events)
      let handle = room.subscribeToTypingNotifications(listener: TypingListener { feed.send($0) })
      followed[id] = (handle, feed)
      rows.start(id)
    }
  }

  private mutating func unfollow(_ id: String) {
    let room = followed.removeValue(forKey: id)
    room?.handle.cancel()
    room?.feed.stop()
    rows.drop(id)
  }

  mutating func stopAll() {
    for id in followed.keys { unfollow(id) }
  }
}

private final class SpaceFiltersListener: SpaceServiceSpaceFiltersListener {
  private let updates: AsyncStream<RoomListEvent>.Continuation

  init(_ updates: AsyncStream<RoomListEvent>.Continuation) {
    self.updates = updates
  }

  func onUpdate(filterUpdates: [SpaceFilterUpdate]) {
    updates.yield(.spaces)
  }
}

/// Queues the SDK's room list updates for `RoomListProxy`, in the order they arrive.
private final class EntriesListener: RoomListEntriesListener {
  private let updates: AsyncStream<RoomListEvent>.Continuation

  init(_ updates: AsyncStream<RoomListEvent>.Continuation) {
    self.updates = updates
  }

  func onUpdate(roomEntriesUpdate: [RoomListEntriesUpdate]) {
    updates.yield(.entries(roomEntriesUpdate))
  }
}

/// The web's archive in the account data (`app.twake.chat.archived_rooms`), kept by every way of leaving a chat.
enum ArchiveAccountData {
  /// Records a room just left, so it shows as archived on every device.
  static func archive(_ room: Room, info: RoomInfo?, client: Client) async {
    await update(
      client: client, roomId: room.id(),
      with: ArchivedRoomEntry(
        roomId: room.id(), name: room.displayName() ?? room.id(), isDirect: info?.isDirect ?? false,
        leftAt: Int64(Date.now.timeIntervalSince1970 * 1000), avatarURL: info?.avatarUrl))
  }

  /// Adds the room, or with `nil` drops it. A failure leaves the archive as it was.
  static func update(client: Client, roomId: String, with entry: ArchivedRoomEntry?) async {
    let current = try? await client.accountData(eventType: RoomArchive.accountDataType)
    guard
      let data = RoomArchive.json(
        updating: current.flatMap { $0 }.map { Data($0.utf8) }, roomId: roomId, with: entry),
      let content = String(data: data, encoding: .utf8)
    else { return }
    do {
      try await client.setAccountData(eventType: RoomArchive.accountDataType, content: content)
    } catch {
      DebugLog.failure("updateArchive", error)
    }
  }
}
