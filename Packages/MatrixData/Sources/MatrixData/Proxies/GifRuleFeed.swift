import Domain
import Foundation
import MatrixRustSDK

final class GifRuleEvents {
  private var seen: Set<String> = []
  private var hasNew = false

  func note(_ item: MatrixRustSDK.TimelineItem) {
    guard let event = item.asEvent(), case .eventId(let id) = event.eventOrTransactionId,
      Self.isRule(event.content)
    else { return }
    if seen.insert(id).inserted { hasNew = true }
  }

  func takeNew() -> Bool {
    defer { hasNew = false }
    return hasNew
  }

  private static func isRule(_ content: TimelineItemContent) -> Bool {
    switch content {
    case .state(_, .custom(let type)), .failedToParseState(let type, _, _):
      type == ChannelSettings.gifsStateType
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
  static func merging(changes: AsyncStream<Void>, states: AsyncStream<SyncState>)
    -> AsyncStream<Void>
  {
    let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let changed = Task {
      for await _ in changes { continuation.yield() }
    }
    let reconnected = Task {
      var previous: SyncState?
      for await state in states {
        if state == .running, let previous, previous != .running { continuation.yield() }
        previous = state
      }
    }
    continuation.onTermination = { _ in
      changed.cancel()
      reconnected.cancel()
    }
    return stream
  }
}
