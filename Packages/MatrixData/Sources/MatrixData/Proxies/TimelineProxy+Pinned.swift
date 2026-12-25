import Domain
import Foundation
import MatrixRustSDK

extension TimelineProxy {
  public func pinnedUpdates() async -> AsyncStream<[TimelineMessage]> {
    let (stream, continuation) = AsyncStream<[TimelineMessage]>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    guard let feed = roomFeed?.pinned, pinnedTask == nil else {
      continuation.finish()
      return stream
    }
    let client = opened?.client
    let isThread = threadRoot != nil
    let memory = pinnedMemory
    let roomId = roomId
    let following = Task { [weak self] in
      let reconnecting = Task {
        guard let client else { return }
        let read: @Sendable () async -> [String]? = {
          await Self.serverPins(client: client.client, roomId: roomId)
        }
        await feed.refresh(read)
        for await _ in await client.reconnections() {
          feed.send(.reconnected)
          await feed.refresh(read)
        }
      }
      defer { reconnecting.cancel() }
      await PinnedEvents.follow(feed, memory: memory, into: continuation) { [weak self] id in
        if isThread { return .found(Self.reference(to: id)) }
        return await self?.pinnedEvent(id) ?? .failed
      }
    }
    pinnedTask = following
    continuation.onTermination = { _ in following.cancel() }
    return stream
  }

  static func serverPins(client: Client, roomId: String) async -> [String]? {
    let path = "rooms/\(ClientServerRequest.encode(roomId))/state/\(PinnedIds.stateType)/"
    guard var request = ClientServerRequest.make(client: client, path: path) else { return nil }
    request.cachePolicy = .reloadIgnoringLocalCacheData
    guard let (status, data) = await ClientServerRequest.answer(request) else { return nil }
    return PinnedIds.read(status: status, data: data)
  }

  private static func reference(to eventId: String) -> TimelineMessage {
    TimelineMessage(
      eventId: eventId, senderId: "", senderName: "", isOwn: false, date: .distantPast,
      body: .text(""))
  }

  private func pinnedEvent(_ eventId: String) async -> PinnedLoad {
    guard let opened else { return .failed }
    let ownUserId = try? opened.client.userId
    if let item = try? await opened.timeline.getEventTimelineItemByEventId(eventId: eventId),
      let message = TimelineItemMapper.message(from: item, ownUserId: ownUserId)
    {
      return message.body == .redacted ? .gone : .found(message)
    }
    do {
      let event = try await opened.room.loadOrFetchEvent(eventId: eventId)
      return Self.pinnedLoad(from: event, ownUserId: ownUserId)
    } catch ClientError.MatrixApi(let kind, _, _, _)
      where kind == .notFound || kind == .forbidden
    {
      return .gone
    } catch {
      return .failed
    }
  }

  private static func pinnedLoad(from event: TimelineEvent, ownUserId: String?) -> PinnedLoad {
    guard case .messageLike(let content)? = try? event.content() else { return .gone }
    if case .roomEncrypted = content { return .failed }
    guard let text = NotificationContentProxy.body(of: content) else { return .gone }
    let senderId = event.senderId()
    return .found(
      TimelineMessage(
        eventId: event.eventId(), senderId: senderId, senderName: senderId,
        isOwn: senderId == ownUserId, date: TimelineItemMapper.date(event.timestamp()),
        body: .text(text)))
  }
}
