import Domain
import Foundation
import MatrixRustSDK

final class EventMarks: @unchecked Sendable {
  private let lock = NSLock()
  private var calls: [String: TimelineMessage.Call?] = [:]
  private var batchIds: [String: String?] = [:]
  private var meetings: [String: (edit: String?, card: MeetingCard?)] = [:]
  private let originalJSON: @Sendable (EventTimelineItem) -> String?
  private let latestEditJSON: @Sendable (EventTimelineItem) -> String?

  init(
    originalJSON: @escaping @Sendable (EventTimelineItem) -> String? = {
      $0.lazyProvider.debugInfo().originalJson
    },
    latestEditJSON: @escaping @Sendable (EventTimelineItem) -> String? = {
      $0.lazyProvider.debugInfo().latestEditJson
    }
  ) {
    self.originalJSON = originalJSON
    self.latestEditJSON = latestEditJSON
  }

  func meeting(of event: EventTimelineItem, isEdited: Bool) -> MeetingCard? {
    lock.withLock {
      let key: String? =
        if case .eventId(let id) = event.eventOrTransactionId { id } else { nil }
      let edit = isEdited ? latestEditJSON(event) : nil
      if let key, let known = meetings[key], known.edit == edit { return known.card }
      guard let original = originalJSON(event) else { return nil }
      let card = MeetingCard.read(originalJSON: original, latestEditJSON: edit)
      if let key { meetings[key] = (edit, card) }
      return card
    }
  }

  func call(of event: EventTimelineItem) -> TimelineMessage.Call? {
    lock.withLock {
      read(event, &calls) { CallEvents.mark(inOriginalJSON: $0) }
    }
  }

  func batchId(of event: EventTimelineItem) -> String? {
    lock.withLock {
      read(event, &batchIds) { MediaBatch.id(inOriginalJSON: $0) }
    }
  }

  private func read<Mark>(
    _ event: EventTimelineItem, _ cache: inout [String: Mark?], _ parse: (String) -> Mark?
  ) -> Mark? {
    let key: String? =
      if case .eventId(let id) = event.eventOrTransactionId { id } else { nil }
    if let key, let known = cache[key] { return known }
    guard let json = originalJSON(event) else { return nil }
    let mark = parse(json)
    if let key { cache.updateValue(mark, forKey: key) }
    return mark
  }
}
