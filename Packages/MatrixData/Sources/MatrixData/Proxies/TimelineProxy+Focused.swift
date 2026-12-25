import Domain
import Foundation
import MatrixRustSDK

extension TimelineProxy {
  public func focusedTimeline(
    on eventId: String
  ) async throws(TimelineError) -> (any Domain.FocusedTimeline)? {
    let opened = try openedState()
    let client = opened.client
    let room = opened.room
    let focus: ProxyFocusedTimeline?
    do {
      focus = try await ProxyFocusedTimeline.open(on: eventId, keys: client.focusKeys) { key in
        let timeline = try await withTimeout(.seconds(15)) {
          try await Self.timeline(
            in: room, configuration: SDKFocusSource.configuration(on: key, showing: eventId))
        }
        return SDKFocusSource(room: room, timeline: timeline, client: client)
      }
    } catch {
      throw Self.failure("focusedTimeline", error)
    }
    guard self.opened?.objects.id == opened.objects.id else {
      await focus?.close()
      throw .unavailable
    }
    guard let focus, let source = focus.source as? SDKFocusSource else { return nil }
    focused.removeAll { $0.value == nil }
    focused.append(WeakFocused(value: source))
    return focus
  }

  func closeFocused() async {
    let open = focused.compactMap(\.value)
    focused = []
    for source in open { await source.stop() }
  }
}

struct WeakFocused {
  weak var value: SDKFocusSource?
}

actor SDKFocusSource: FocusSource {
  static let contextEvents: UInt16 = 30

  nonisolated let timeline: Timeline
  private let room: Room
  private let client: ClientProxy
  private var objects: SyncBoundObjects?
  private var diffs: AsyncStream<[TimelineDiff]>.Continuation?
  private var applying: Task<Void, Never>?
  private var isStopped = false

  init(room: Room, timeline: Timeline, client: ClientProxy) {
    self.room = room
    self.timeline = timeline
    self.client = client
  }

  static func configuration(on key: String, showing target: String) -> TimelineConfiguration {
    TimelineConfiguration(
      focus: .event(
        eventId: key, numContextEvents: contextEvents,
        threadMode: .automatic(hideThreadedEvents: true)),
      filter: .all, internalIdPrefix: "focus-\(target)", dateDividerMode: .daily,
      trackReadReceipts: .allEvents, reportUtds: false)
  }

  func isOutsideThreads(_ eventId: String) async -> Bool {
    guard let target = try? await timeline.getEventTimelineItemByEventId(eventId: eventId),
      case .msgLike(let content) = target.content
    else { return false }
    return content.threadRoot == nil
  }

  func items() async throws -> AsyncStream<[Domain.TimelineItem]> {
    let ownUserId = try? client.userId
    let (items, itemsContinuation) = AsyncStream<[Domain.TimelineItem]>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    let (diffs, diffsContinuation) = AsyncStream<[TimelineDiff]>.makeStream()
    let applying = Task { [client] in
      var list = TimelineList()
      let marks = EventMarks()
      for await batch in diffs {
        guard !Task.isCancelled else { continue }
        var changes: [ListDiff<Domain.TimelineItem?>] = []
        for diff in batch {
          changes.append(
            await ListDiff(diff).map {
              TimelineItemMapper.item($0, ownUserId: ownUserId, marks: marks)
            })
        }
        if let items = list.apply(changes).items { itemsContinuation.yield(items) }
      }
      itemsContinuation.finish()
      withExtendedLifetime(client) {}
    }
    let handle = await timeline.addListener(listener: DiffListener(diffsContinuation))
    let objects = SyncBoundObjects(entries: handle, objects: [room, timeline])
    guard await client.keepWhileSyncing(objects), !isStopped else {
      await objects.cancelEntries()
      diffsContinuation.finish()
      applying.cancel()
      throw TimelineError.unavailable
    }
    self.objects = objects
    self.diffs = diffsContinuation
    self.applying = applying
    timeline.retryDecryption(sessionIds: [])
    return items
  }

  func paginate(forwards: Bool) async throws -> Bool {
    forwards
      ? try await timeline.paginateForwards(numEvents: TimelineProxy.pageSize)
      : try await timeline.paginateBackwards(numEvents: TimelineProxy.pageSize)
  }

  func stop() async {
    isStopped = true
    diffs?.finish()
    applying?.cancel()
    if let objects { await client.release(objects.id) }
    objects = nil
  }
}
