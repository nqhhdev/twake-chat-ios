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
  private var previous: [String: TimelineMessage]

  init(previous: [TimelineMessage] = []) {
    self.previous = Dictionary(
      previous.compactMap { message in message.eventId.map { ($0, message) } },
      uniquingKeysWith: { first, _ in first })
  }

  var messages: [TimelineMessage] { ids.compactMap { found[$0] ?? previous[$0] } }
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
          forget(id)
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
      case .gone: forget(id)
      case .failed: failed.insert(id)
      }
    }
  }

  mutating func startGroup(of size: Int) -> [String] {
    guard loading.isEmpty else { return [] }
    let wanted = ids.reversed().filter {
      found[$0] == nil && !gone.contains($0) && !failed.contains($0)
    }
    let group = Array(wanted.prefix(size))
    loading = Set(group)
    return group
  }

  private mutating func forget(_ id: String) {
    found[id] = nil
    previous[id] = nil
    gone.insert(id)
  }
}

enum PinnedIds {
  static let stateType = "m.room.pinned_events"

  static func read(status: Int, data: Data) -> [String]? {
    guard let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return nil
    }
    if status == 404 { return body["errcode"] as? String == "M_NOT_FOUND" ? [] : nil }
    guard status == 200 else { return nil }
    guard let pinned = body["pinned"] else { return [] }
    return pinned as? [String]
  }

  static func changing(_ ids: [String], eventId: String, isPinned: Bool) -> [String] {
    if !isPinned { return ids.filter { $0 != eventId } }
    return ids.contains(eventId) ? ids : ids + [eventId]
  }

  static func content(_ ids: [String]) -> String? {
    guard let data = try? JSONSerialization.data(withJSONObject: ["pinned": ids]) else {
      return nil
    }
    return String(data: data, encoding: .utf8)
  }
}

struct PinnedServer: Sendable {
  var accountId: String
  var limit: Duration = .seconds(30)
  let read: @Sendable () async -> [String]?
  let write: @Sendable ([String]) async throws(TimelineError) -> Void
}

actor PinnedWrites {
  static let shared = PinnedWrites()

  private var tails: [String: Task<Void, Never>] = [:]

  func run<T: Sendable>(
    account: String, room: String, limit: Duration, expired: T,
    _ change: @escaping @Sendable () async -> T
  ) async -> T {
    let key = account + " " + room
    let previous = tails[key]
    let task = Task {
      await previous?.value
      return await Self.bounded(limit, expired: expired, change)
    }
    tails[key] = Task { _ = await task.value }
    return await task.value
  }

  private static func bounded<T: Sendable>(
    _ limit: Duration, expired: T, _ change: @escaping @Sendable () async -> T
  ) async -> T {
    let (answers, continuation) = AsyncStream<T>.makeStream()
    let work = Task { continuation.yield(await change()) }
    let timer = Task {
      try? await Task.sleep(for: limit)
      continuation.yield(expired)
    }
    var iterator = answers.makeAsyncIterator()
    let first = await iterator.next() ?? expired
    work.cancel()
    timer.cancel()
    return first
  }
}

final class PinnedMemory: Sendable {
  private let shown = OSAllocatedUnfairLock(initialState: [TimelineMessage]())

  var messages: [TimelineMessage] {
    get { shown.withLock { $0 } }
    set { shown.withLock { $0 = newValue } }
  }
}

final class PinnedFeed: Sendable {
  let inputs: AsyncStream<PinnedInput>
  private let continuation: AsyncStream<PinnedInput>.Continuation
  private let ids = OSAllocatedUnfairLock(initialState: Set<String>())
  private let turns = OSAllocatedUnfairLock(initialState: 0)

  init() {
    (inputs, continuation) = AsyncStream<PinnedInput>.makeStream()
  }

  func pin(_ next: [String]) {
    ids.withLock { $0 = Set(next) }
    continuation.yield(.pins(next))
  }

  func wrote(_ next: [String]) {
    turns.withLock { $0 += 1 }
    pin(next)
  }

  func refresh(_ read: @Sendable () async -> [String]?) async {
    let turn = turns.withLock {
      $0 += 1
      return $0
    }
    guard let next = await read(), turns.withLock({ $0 }) == turn else { return }
    pin(next)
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
    _ feed: PinnedFeed, memory: PinnedMemory = PinnedMemory(),
    into output: AsyncStream<[TimelineMessage]>.Continuation,
    fetch: @escaping @Sendable (String) async -> PinnedLoad
  ) async {
    var state = PinnedState(previous: memory.messages)
    var shown: [TimelineMessage]?
    var fetches: [String: Task<Void, Never>] = [:]
    for await input in feed.inputs {
      if Task.isCancelled { break }
      if case .loaded(let id, _) = input { fetches[id] = nil }
      state.apply(input)
      var isGroupDone = true
      if case .loaded = input { isGroupDone = !state.isLoading }
      let messages = state.messages
      for id in state.startGroup(of: width) {
        fetches[id] = Task {
          guard !Task.isCancelled else { return }
          feed.send(.loaded(id, await fetch(id)))
        }
      }
      if isGroupDone, messages != shown, !messages.isEmpty || !state.isLoading {
        shown = messages
        memory.messages = messages
        output.yield(messages)
      }
    }
    for fetch in fetches.values { fetch.cancel() }
    output.finish()
  }
}
