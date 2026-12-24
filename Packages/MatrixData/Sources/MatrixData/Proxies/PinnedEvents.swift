import Domain
import Foundation
import os

enum PinnedLoad: Sendable, Equatable {
  case found(TimelineMessage)
  case gone
  case failed
}

enum PinnedInput: Sendable {
  case pins([String])
  case changed([TimelineMessage])
  case reconnected
  case loaded(String, PinnedLoad)
}

struct PinnedState {
  private var ids: [String] = []
  private var found: [String: TimelineMessage] = [:]
  private var gone: Set<String> = []
  private var failed: Set<String> = []
  private var loading: Set<String> = []

  var messages: [TimelineMessage] { ids.compactMap { found[$0] } }
  var isLoading: Bool { !loading.isEmpty }

  mutating func apply(_ input: PinnedInput) {
    switch input {
    case .pins(let next):
      ids = next
      failed = []
      let pinned = Set(next)
      found = found.filter { pinned.contains($0.key) }
    case .reconnected:
      failed = []
    case .changed(let messages):
      for message in messages {
        guard let id = message.eventId, ids.contains(id) else { continue }
        failed.remove(id)
        if message.body == .redacted {
          found[id] = nil
          gone.insert(id)
        } else {
          gone.remove(id)
          found[id] = message
        }
      }
    case .loaded(let id, let load):
      loading.remove(id)
      guard ids.contains(id), found[id] == nil, !gone.contains(id) else { return }
      switch load {
      case .found(let message): found[id] = message
      case .gone: gone.insert(id)
      case .failed: failed.insert(id)
      }
    }
  }

  mutating func startLoading(upTo limit: Int) -> [String] {
    var started: [String] = []
    for id in ids where loading.count < limit {
      guard found[id] == nil, !gone.contains(id), !failed.contains(id), !loading.contains(id)
      else { continue }
      loading.insert(id)
      started.append(id)
    }
    return started
  }
}

final class PinnedFeed: Sendable {
  let inputs: AsyncStream<PinnedInput>
  private let continuation: AsyncStream<PinnedInput>.Continuation
  private let ids = OSAllocatedUnfairLock(initialState: Set<String>())

  init() {
    (inputs, continuation) = AsyncStream<PinnedInput>.makeStream()
  }

  func pin(_ next: [String]) {
    ids.withLock { $0 = Set(next) }
    continuation.yield(.pins(next))
  }

  func note(_ items: [TimelineItem]) {
    let pinned = ids.withLock { $0 }
    guard !pinned.isEmpty else { return }
    var messages: [TimelineMessage] = []
    for case .message(let message) in items.map(\.kind) {
      if let id = message.eventId, pinned.contains(id) { messages.append(message) }
    }
    if !messages.isEmpty { continuation.yield(.changed(messages)) }
  }

  func send(_ input: PinnedInput) {
    continuation.yield(input)
  }

  func finish() {
    continuation.finish()
  }
}

enum PinnedEvents {
  static let width = 4

  static func follow(
    _ feed: PinnedFeed, into output: AsyncStream<[TimelineMessage]>.Continuation,
    fetch: @escaping @Sendable (String) async -> PinnedLoad
  ) async {
    var state = PinnedState()
    var shown: [TimelineMessage]?
    var fetches: [String: Task<Void, Never>] = [:]
    for await input in feed.inputs {
      if Task.isCancelled { break }
      if case .loaded(let id, _) = input { fetches[id] = nil }
      state.apply(input)
      for id in state.startLoading(upTo: width) {
        fetches[id] = Task {
          guard !Task.isCancelled else { return }
          feed.send(.loaded(id, await fetch(id)))
        }
      }
      let messages = state.messages
      if messages != shown, !messages.isEmpty || !state.isLoading {
        shown = messages
        output.yield(messages)
      }
    }
    for fetch in fetches.values { fetch.cancel() }
    output.finish()
  }
}
