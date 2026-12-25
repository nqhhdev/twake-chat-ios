import Domain
import os

protocol FocusSource: AnyObject, Sendable {
  func isOutsideThreads(_ eventId: String) async -> Bool
  func items() async throws -> AsyncStream<[Domain.TimelineItem]>
  func paginate(forwards: Bool) async throws -> Bool
  func stop() async
}

final class FocusKeys: Sendable {
  static let reach = 8

  private struct State {
    var used: Set<String> = []
    var neighbours: [String: [String: Int]] = [:]
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  func claim(for target: String) -> String? {
    state.withLock { state in
      let known = state.neighbours[target] ?? [:]
      let near = known.sorted { ($0.value, $0.key) < ($1.value, $1.key) }
      let key = ([target] + near.map(\.key)).first { !state.used.contains($0) }
      if let key { state.used.insert(key) }
      return key
    }
  }

  func giveBack(_ key: String) {
    state.withLock { _ = $0.used.remove(key) }
  }

  func miss(_ key: String, for target: String) {
    state.withLock {
      $0.used.remove(key)
      $0.neighbours[target]?[key] = nil
    }
  }

  func note(_ items: [Domain.TimelineItem]) {
    let messages: [TimelineMessage] = items.compactMap {
      if case .message(let message) = $0.kind, message.eventId != nil { message } else { nil }
    }
    state.withLock { state in
      for (index, message) in messages.enumerated() {
        guard let eventId = message.eventId else { continue }
        for distance in 1...Self.reach {
          for near in [index - distance, index + distance] where messages.indices.contains(near) {
            guard messages[near].thread == nil, let key = messages[near].eventId else { continue }
            let known = state.neighbours[eventId]?[key] ?? distance
            state.neighbours[eventId, default: [:]][key] = min(known, distance)
          }
        }
      }
    }
  }
}

final class ProxyFocusedTimeline: Domain.FocusedTimeline {
  static let attempts = 3

  let items: AsyncStream<[Domain.TimelineItem]>
  let source: any FocusSource

  private let keys: FocusKeys
  private let key: String
  private let isSettled = OSAllocatedUnfairLock(initialState: false)

  private init(
    source: any FocusSource, raw: AsyncStream<[Domain.TimelineItem]>, keys: FocusKeys,
    key: String
  ) {
    self.source = source
    self.keys = keys
    self.key = key
    let (items, continuation) = AsyncStream<[Domain.TimelineItem]>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    self.items = items
    Task {
      for await list in raw {
        keys.note(list)
        continuation.yield(list)
      }
      continuation.finish()
    }
  }

  static func open(
    on target: String, keys: FocusKeys,
    build: @Sendable (_ key: String) async throws -> any FocusSource
  ) async throws -> ProxyFocusedTimeline? {
    for _ in 0..<attempts {
      guard let key = keys.claim(for: target) else { return nil }
      let source: any FocusSource
      do {
        source = try await build(key)
      } catch {
        keys.giveBack(key)
        throw error
      }
      if await source.isOutsideThreads(target) {
        do {
          let raw = try await source.items()
          return ProxyFocusedTimeline(source: source, raw: raw, keys: keys, key: key)
        } catch {
          await source.stop()
          keys.giveBack(key)
          throw error
        }
      }
      await source.stop()
      if key == target {
        keys.giveBack(key)
        return nil
      }
      keys.miss(key, for: target)
    }
    return nil
  }

  func loadOlder() async throws(TimelineError) -> Bool {
    try await paginate(forwards: false)
  }

  func loadNewer() async throws(TimelineError) -> Bool {
    try await paginate(forwards: true)
  }

  func markShown() {
    isSettled.withLock { $0 = true }
  }

  func close() async {
    let isUnshown = isSettled.withLock { settled in
      defer { settled = true }
      return !settled
    }
    if isUnshown { keys.giveBack(key) }
    await source.stop()
  }

  private func paginate(forwards: Bool) async throws(TimelineError) -> Bool {
    do {
      return try await source.paginate(forwards: forwards)
    } catch {
      throw TimelineProxy.failure("paginateFocused", error)
    }
  }
}
