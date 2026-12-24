import Domain
import MatrixRustSDK

enum PinnedInput: Sendable {
  case ids([String])
  case diffs([TimelineDiff])
}

extension TimelineProxy {
  public func pinnedUpdates() async -> AsyncStream<[TimelineMessage]> {
    let (stream, continuation) = AsyncStream<[TimelineMessage]>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    guard let opened, let feed = roomFeed else {
      continuation.finish()
      return stream
    }
    let ownUserId = try? opened.client.userId
    let following = Task { [weak self] in
      var ids: [String] = []
      var list = TimelineList()
      var items: [Domain.TimelineItem] = []
      var shown: [TimelineMessage]?
      var isOpen = false
      var hasItems = false
      let marks = EventMarks()
      for await input in feed.pins {
        guard !Task.isCancelled else { break }
        switch input {
        case .ids(let next):
          ids = next
          if !isOpen, !ids.isEmpty {
            isOpen = await self?.openPinnedTimeline(into: feed.pinsContinuation) ?? false
          }
        case .diffs(let batch):
          var changes: [ListDiff<Domain.TimelineItem?>] = []
          for diff in batch {
            changes.append(
              await ListDiff(diff).map {
                TimelineItemMapper.item($0, ownUserId: ownUserId, marks: marks)
              })
          }
          if let next = list.apply(changes).items { items = next }
          hasItems = true
        }
        guard ids.isEmpty || hasItems else { continue }
        let next = PinnedEvents.messages(in: items, pinned: ids)
        if next != shown {
          shown = next
          continuation.yield(next)
        }
      }
      continuation.finish()
    }
    continuation.onTermination = { _ in following.cancel() }
    return stream
  }

  private func openPinnedTimeline(
    into inputs: AsyncStream<PinnedInput>.Continuation
  ) async -> Bool {
    guard let opened else { return false }
    let configuration = TimelineConfiguration(
      focus: .pinnedEvents, filter: .all, internalIdPrefix: "pinned", dateDividerMode: .daily,
      trackReadReceipts: .disabled, reportUtds: false)
    let timeline: Timeline
    do {
      timeline = try await Self.timeline(in: opened.room, configuration: configuration)
    } catch {
      DebugLog.failure("openPinnedTimeline", error)
      return false
    }
    let (diffs, continuation) = AsyncStream<[TimelineDiff]>.makeStream()
    let forwarding = Task {
      for await batch in diffs { inputs.yield(.diffs(batch)) }
    }
    let handle = await timeline.addListener(listener: DiffListener(continuation))
    let objects = SyncBoundObjects(entries: handle, objects: [timeline])
    let kept = await opened.client.keepWhileSyncing(objects)
    guard kept, self.opened?.objects.id == opened.objects.id else {
      if kept {
        await opened.client.release(objects.id)
      } else {
        await objects.cancelEntries()
      }
      continuation.finish()
      forwarding.cancel()
      return false
    }
    pinnedObjects = objects
    Task { [timeline] in await timeline.fetchMembers() }
    return true
  }
}
