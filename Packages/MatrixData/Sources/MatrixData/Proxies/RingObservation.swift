import Domain
import Foundation
import MatrixRustSDK

struct RingEventUpdate: Sendable, Equatable {
  let sentAt: Date
  let declinedBy: [String]
}

enum RingObservation {
  static func updates(
    of ringEventId: String, in room: Room, keeping client: ClientProxy
  ) -> (updates: AsyncStream<RingEventUpdate>, task: Task<Void, Never>) {
    let (updates, continuation) = AsyncStream<RingEventUpdate>.makeStream()
    let task = Task {
      let (diffs, feed) = AsyncStream<[TimelineDiff]>.makeStream()
      defer { continuation.finish() }
      do {
        let timeline = try await StoreLock.retrying { try await room.timeline() }
        let handle = await timeline.addListener(listener: RingTimelineListener(feed))
        defer { handle.cancel() }
        for await batch in diffs {
          for item in batch.flatMap(Self.items) {
            if let update = update(of: ringEventId, in: item) { continuation.yield(update) }
          }
        }
        withExtendedLifetime((timeline, client)) {}
      } catch {
        DebugLog.failure("ringTimeline", error)
      }
    }
    return (updates, task)
  }

  static func peerDecline(
    of ringIds: AsyncStream<String>, roomId: String, keeping client: ClientProxy, ownUserId: String
  ) -> AsyncStream<Void> {
    let (stream, continuation) = AsyncStream<Void>.makeStream()
    let watching = Task {
      defer { continuation.finish() }
      guard let room = try? client.client.getRoom(roomId: roomId) else { return }
      for await ringEventId in ringIds {
        let observed = updates(of: ringEventId, in: room, keeping: client)
        defer { observed.task.cancel() }
        for await update in observed.updates
        where OutgoingRing.isDeclined(
          by: update.declinedBy, ownUserId: ownUserId,
          memberCount: Int(room.activeMembersCount()),
          participants: room.activeRoomCallParticipants())
        {
          continuation.yield(())
          return
        }
        return
      }
    }
    continuation.onTermination = { _ in watching.cancel() }
    return stream
  }

  private static func items(in diff: TimelineDiff) -> [MatrixRustSDK.TimelineItem] {
    switch diff {
    case .append(let values), .reset(let values): values
    case .pushFront(let value), .pushBack(let value): [value]
    case .insert(_, let value), .set(_, let value): [value]
    case .clear, .popFront, .popBack, .remove, .truncate: []
    }
  }

  private static func update(of ringEventId: String, in item: MatrixRustSDK.TimelineItem)
    -> RingEventUpdate?
  {
    guard let event = item.asEvent(), case .eventId(let id) = event.eventOrTransactionId,
      id == ringEventId, case .rtcNotification(_, let declinedBy, _, _, _) = event.content
    else { return nil }
    return RingEventUpdate(
      sentAt: Date(timeIntervalSince1970: TimeInterval(event.timestamp) / 1000),
      declinedBy: declinedBy)
  }
}

private final class RingTimelineListener: TimelineListener {
  private let feed: AsyncStream<[TimelineDiff]>.Continuation

  init(_ feed: AsyncStream<[TimelineDiff]>.Continuation) {
    self.feed = feed
  }

  func onUpdate(diff: [TimelineDiff]) {
    feed.yield(diff)
  }
}
