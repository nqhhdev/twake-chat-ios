import Foundation

public enum IncomingAnnouncement: Sendable, Equatable {
  case message(TimelineMessage)
  case several(Int)
}

@MainActor
public final class IncomingAnnouncer {
  private static let window = Duration.seconds(1)
  private static let spacing = Duration.seconds(3)
  private static let typingQuiet: TimeInterval = 5

  private let clock: any Clock<Duration>
  private let now: @MainActor () -> Date
  private let canSpeak: @MainActor () -> Bool
  private let speak: @MainActor (IncomingAnnouncement) -> Void
  private var arrivals = IncomingArrivals()
  private var latest: [TimelineItem] = []
  private var waiting: [String] = []
  private var typedAt: Date?
  private var pacing: Task<Void, Never>?

  public init(
    clock: any Clock<Duration> = ContinuousClock(),
    now: @escaping @MainActor () -> Date = { Date() },
    canSpeak: @escaping @MainActor () -> Bool,
    speak: @escaping @MainActor (IncomingAnnouncement) -> Void
  ) {
    self.clock = clock
    self.now = now
    self.canSpeak = canSpeak
    self.speak = speak
  }

  public func observe(_ items: [TimelineItem], isLive: Bool) {
    latest = items
    guard isLive else {
      arrivals = IncomingArrivals()
      waiting = []
      return
    }
    waiting += arrivals.observe(items, at: now())
    if !waiting.isEmpty { startPacing() }
  }

  public func userTyped() {
    typedAt = now()
  }

  public func messageSent() {
    typedAt = nil
  }

  public func stop() {
    pacing?.cancel()
    pacing = nil
    arrivals = IncomingArrivals()
    waiting = []
    latest = []
  }

  private var isTyping: Bool {
    typedAt.map { now().timeIntervalSince($0) < Self.typingQuiet } ?? false
  }

  private func startPacing() {
    guard pacing == nil else { return }
    pacing = Task { [weak self, clock] in
      while !Task.isCancelled {
        repeat {
          try? await clock.sleep(for: Self.window)
        } while !Task.isCancelled && self?.isTyping == true
        guard !Task.isCancelled, self?.flush() == true else { break }
        try? await clock.sleep(for: Self.spacing)
        guard !Task.isCancelled, self?.waiting.isEmpty == false else { break }
      }
      if !Task.isCancelled { self?.pacing = nil }
    }
  }

  private func flush() -> Bool {
    let ids = Set(waiting)
    waiting = []
    guard canSpeak() else { return false }
    let messages = latest.compactMap { item -> TimelineMessage? in
      guard case .message(let message) = item.kind, let id = message.eventId, ids.contains(id),
        IncomingArrivals.isReadable(message.body)
      else { return nil }
      return message
    }
    guard let first = messages.first else { return false }
    speak(messages.count == 1 ? .message(first) : .several(messages.count))
    return true
  }
}

struct IncomingArrivals {
  private var isPrimed = false
  private var seen: Set<String> = []
  private var undecrypted: Set<String> = []
  private var newest = Date.distantPast

  static func isReadable(_ body: TimelineMessage.Body) -> Bool {
    switch body {
    case .redacted, .unableToDecrypt, .unsupported: false
    default: true
    }
  }

  mutating func observe(_ items: [TimelineItem], at now: Date) -> [String] {
    let messages = items.compactMap { item -> (id: String, message: TimelineMessage)? in
      guard case .message(let message) = item.kind, let id = message.eventId else { return nil }
      return (id, message)
    }
    guard isPrimed else {
      isPrimed = true
      seen = Set(messages.map(\.id))
      newest = messages.map(\.message.date).max() ?? now
      return []
    }
    let anchor = messages.lastIndex { seen.contains($0.id) }
    var arrived: [String] = []
    for (index, entry) in messages.enumerated() {
      let (id, message) = entry
      if seen.contains(id) {
        if undecrypted.contains(id), Self.isReadable(message.body) {
          undecrypted.remove(id)
          arrived.append(id)
        }
        continue
      }
      seen.insert(id)
      let isAfterSeen = anchor.map { index > $0 } ?? false
      guard !message.isOwn, isAfterSeen || message.date > newest else { continue }
      if case .unableToDecrypt = message.body {
        undecrypted.insert(id)
      } else if Self.isReadable(message.body) {
        arrived.append(id)
      }
    }
    newest = messages.map(\.message.date).reduce(newest, max)
    return arrived
  }
}
