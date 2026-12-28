import Domain
import Foundation
import MatrixRustSDK

/// `ActivityReactionsRepository` on the history the SDK already holds, as the web reads its loaded timelines (D58): each
/// room's live timeline, threads included, is opened from the event cache, its first items are read, and it is closed.
/// Nothing is paginated or asked of the server. Nothing here logs message content (ADR 0009).
public actor ActivityReactionsProxy: ActivityReactionsRepository {
  private let clientProxy: @Sendable () async -> ClientProxy?

  public init(authentication: MatrixAuthenticationRepository) {
    clientProxy = { await authentication.clientProxy }
  }

  /// How long a room's timeline may take to hand its first items; a room with nothing cached may send none.
  static let firstItemsTimeout: Duration = .seconds(2)

  public func reactions(inRooms roomIds: [String]) async -> [String: [ActivityReaction]] {
    guard let clientProxy = await clientProxy(), let ownUserId = try? clientProxy.userId else {
      return [:]
    }
    let client = clientProxy.client
    return await Self.read(roomIds) { roomId in
      await Self.open(roomId: roomId, client: client)
    } reactions: { roomId, opened in
      await Self.reactions(roomId: roomId, opened: opened, ownUserId: ownUserId)
    }
  }

  enum Opening<Source: Sendable>: Sendable {
    case notJoined, failed
    case opened(Source)
  }

  static func read<Source: Sendable>(
    _ roomIds: [String], open: @escaping @Sendable (String) async -> Opening<Source>,
    reactions: @escaping @Sendable (String, Source) async -> [ActivityReaction]?
  ) async -> [String: [ActivityReaction]] {
    await ConcurrentRoomWork.collect(roomIds) { roomId in
      switch await open(roomId) {
      case .notJoined: []
      case .failed: nil
      case .opened(let source): await reactions(roomId, source)
      }
    }
  }

  private struct Opened: Sendable {
    let room: Room
    let timeline: Timeline
  }

  private static func open(roomId: String, client: Client) async -> Opening<Opened> {
    guard let room = try? client.getRoom(roomId: roomId) else { return .failed }
    guard room.membership() == .joined else { return .notJoined }
    guard let timeline = try? await room.timelineWithConfiguration(configuration: configuration)
    else { return .failed }
    return .opened(Opened(room: room, timeline: timeline))
  }

  private static func reactions(roomId: String, opened: Opened, ownUserId: String) async
    -> [ActivityReaction]?
  {
    guard let items = await firstItems(of: opened.timeline) else { return nil }
    let room = opened.room
    let roomName = RoomSummaryMapper.name(room.displayName())
    var names: [String: String] = [:]
    var result: [ActivityReaction] = []
    for found in Self.ownReactions(in: items, ownUserId: ownUserId) {
      if names[found.senderId] == nil {
        names[found.senderId] =
          ((try? await room.memberDisplayName(userId: found.senderId)) ?? nil)
          .flatMap { $0.isEmpty ? nil : $0 } ?? found.senderId
      }
      result.append(
        ActivityReaction(
          roomId: roomId, roomName: roomName, eventId: found.eventId, key: found.key,
          senderId: found.senderId, senderName: names[found.senderId] ?? found.senderId,
          reactedAt: found.reactedAt, messageText: found.messageText))
    }
    return ActivityReactions.newest(result, ownUserId: ownUserId)
  }

  /// The main timeline with the threads' replies in it, as the web reads both; no read receipts.
  static var configuration: TimelineConfiguration {
    TimelineConfiguration(
      focus: .live(hideThreadedEvents: false), filter: .all, internalIdPrefix: "activity",
      dateDividerMode: .daily, trackReadReceipts: .disabled, reportUtds: false)
  }

  private static func firstItems(of timeline: Timeline) async -> [MatrixRustSDK.TimelineItem]? {
    let (diffs, continuation) = AsyncStream<[TimelineDiff]>.makeStream()
    let handle = await timeline.addListener(listener: DiffListener(continuation))
    defer {
      handle.cancel()
      continuation.finish()
    }
    let first = try? await withTimeout(firstItemsTimeout) {
      var iterator = diffs.makeAsyncIterator()
      return await iterator.next()
    }
    guard !Task.isCancelled, let batch = first ?? nil else { return nil }
    var items: [MatrixRustSDK.TimelineItem] = []
    for diff in batch { ListDiff(diff).apply(to: &items) }
    return items
  }

  /// A reaction found on one of the user's messages, before the sender's name is looked up.
  struct Found: Equatable {
    let eventId: String
    let key: String
    let senderId: String
    let reactedAt: Date
    let messageText: String?
  }

  /// The reactions of other people on the user's sent messages among these items.
  static func ownReactions(in items: [MatrixRustSDK.TimelineItem], ownUserId: String) -> [Found] {
    items.compactMap { $0.asEvent() }.flatMap { event in
      ownReactions(on: event, ownUserId: ownUserId)
    }
  }

  static func ownReactions(on event: EventTimelineItem, ownUserId: String) -> [Found] {
    guard event.isOwn, case .eventId(let eventId) = event.eventOrTransactionId,
      case .msgLike(let message) = event.content
    else { return [] }
    if case .redacted = message.kind { return [] }
    let text = TimelineItemMapper.line(of: event.content)
    return event.reactions.flatMap { reaction in
      reaction.senders.filter { $0.senderId != ownUserId }.map { sender in
        Found(
          eventId: eventId, key: reaction.key, senderId: sender.senderId,
          reactedAt: Date(timeIntervalSince1970: TimeInterval(sender.timestamp) / 1000),
          messageText: text)
      }
    }
  }
}
