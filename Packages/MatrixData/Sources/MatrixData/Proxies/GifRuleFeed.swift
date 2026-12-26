import Domain
import Foundation
import MatrixRustSDK

final class GifRuleEvents {
  private var seen: Set<String> = []
  private var hasNew = false
  private let matches: (TimelineItemContent) -> Bool

  init(matching matches: @escaping (TimelineItemContent) -> Bool = GifRuleEvents.isRule) {
    self.matches = matches
  }

  static func isPins(_ content: TimelineItemContent) -> Bool {
    if case .state(_, .roomPinnedEvents) = content { true } else { false }
  }

  static func isMeeting(_ content: TimelineItemContent) -> Bool {
    isState(content, of: MeetingCard.contentKey)
  }

  func note(_ item: MatrixRustSDK.TimelineItem) {
    guard let event = item.asEvent(), case .eventId(let id) = event.eventOrTransactionId,
      matches(event.content)
    else { return }
    if seen.insert(id).inserted { hasNew = true }
  }

  func takeNew() -> Bool {
    defer { hasNew = false }
    return hasNew
  }

  static func isRule(_ content: TimelineItemContent) -> Bool {
    isState(content, of: ChannelSettings.gifsStateType)
  }

  private static func isState(_ content: TimelineItemContent, of stateType: String) -> Bool {
    switch content {
    case .state(_, .custom(let type)), .failedToParseState(let type, _, _):
      type == stateType
    default:
      false
    }
  }
}

actor GifRuleFeed {
  static let shared = GifRuleFeed()

  private struct Key: Hashable {
    let accountId: String
    let roomId: String
  }

  private var followers: [Key: [UUID: AsyncStream<Void>.Continuation]] = [:]

  func changes(accountId: String, roomId: String) -> AsyncStream<Void> {
    let key = Key(accountId: accountId, roomId: roomId)
    let id = UUID()
    let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    followers[key, default: [:]][id] = continuation
    continuation.onTermination = { _ in Task { await self.remove(id, key: key) } }
    return stream
  }

  func changed(accountId: String, roomId: String) {
    let key = Key(accountId: accountId, roomId: roomId)
    for continuation in followers[key, default: [:]].values { continuation.yield() }
  }

  private func remove(_ id: UUID, key: Key) {
    followers[key]?[id] = nil
    if followers[key]?.isEmpty == true { followers[key] = nil }
  }
}

enum GifRuleSignals {
  static func merging(changes: AsyncStream<Void>, reconnections: AsyncStream<Void>)
    -> AsyncStream<Void>
  {
    let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let changed = Task {
      for await _ in changes { continuation.yield() }
    }
    let reconnected = Task {
      for await _ in reconnections { continuation.yield() }
    }
    continuation.onTermination = { _ in
      changed.cancel()
      reconnected.cancel()
    }
    return stream
  }
}
