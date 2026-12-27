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
  static let buildLimit: Duration = .seconds(15)
  static let firstListLimit: Duration = .seconds(5)

  let items: AsyncStream<[Domain.TimelineItem]>
  let source: any FocusSource

  private init(
    source: any FocusSource, first: [Domain.TimelineItem],
    rest: AsyncStream<[Domain.TimelineItem]>, keys: FocusKeys
  ) {
    self.source = source
    let (items, continuation) = AsyncStream<[Domain.TimelineItem]>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    self.items = items
    continuation.yield(first)
    Task {
      for await list in rest {
        keys.note(list)
        continuation.yield(list)
      }
      continuation.finish()
    }
  }

  static func open(
    on target: String, keys: FocusKeys,
    build: @escaping @Sendable (_ key: String) async throws -> any FocusSource
  ) async throws -> ProxyFocusedTimeline? {
    for _ in 0..<attempts {
      try Task.checkCancellation()
      guard let key = keys.claim(for: target) else { return nil }
      let building = Task { try await build(key) }
      let source: any FocusSource
      do {
        source = try await withTimeout(buildLimit) { try await building.value }
      } catch {
        if Task.isCancelled {
          giveBack(key, to: keys, after: building)
        } else if !(error is WaitTimeout) {
          keys.giveBack(key)
        }
        throw error
      }
      let rest: AsyncStream<[Domain.TimelineItem]>
      let first: [Domain.TimelineItem]
      do {
        let lists = try await source.items()
        first = try await withTimeout(firstListLimit) {
          for await list in lists { return list }
          throw TimelineError.unavailable
        }
        rest = lists
      } catch {
        await source.stop()
        if Task.isCancelled { keys.giveBack(key) }
        throw error
      }
      keys.note(first)
      if await source.isOutsideThreads(target) {
        return ProxyFocusedTimeline(source: source, first: first, rest: rest, keys: keys)
      }
      await source.stop()
      if key == target { return nil }
    }
    return nil
  }

  private static func giveBack(
    _ key: String, to keys: FocusKeys, after building: Task<any FocusSource, any Error>
  ) {
    Task {
      if let late = try? await building.value { await late.stop() }
      keys.giveBack(key)
    }
  }

  func loadOlder() async throws(TimelineError) -> Bool {
    try await paginate(forwards: false)
  }

  func loadNewer() async throws(TimelineError) -> Bool {
    try await paginate(forwards: true)
  }

  func close() async {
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
