import Foundation

public final class TestClock: Clock, @unchecked Sendable {
  public struct Instant: InstantProtocol {
    public let offset: Duration

    public func advanced(by duration: Duration) -> Instant {
      Instant(offset: offset + duration)
    }

    public func duration(to other: Instant) -> Duration { other.offset - offset }

    public static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
  }

  private typealias Waiting = CheckedContinuation<Void, any Error>

  private struct Sleeper {
    let deadline: Instant
    let continuation: Waiting
  }

  private let lock = NSLock()
  private var current = Instant(offset: .zero)
  private var sleepers: [UUID: Sleeper] = [:]

  public init() {}

  public var now: Instant { lock.withLock { current } }

  public var minimumResolution: Duration { .zero }

  public var sleeperCount: Int { lock.withLock { sleepers.count } }

  public func sleep(until deadline: Instant, tolerance: Duration?) async throws {
    let id = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: Waiting) in
        register(Sleeper(deadline: deadline, continuation: continuation), id: id)
      }
    } onCancel: {
      cancel(id)
    }
  }

  private func register(_ sleeper: Sleeper, id: UUID) {
    lock.lock()
    defer { lock.unlock() }
    if Task.isCancelled {
      sleeper.continuation.resume(throwing: CancellationError())
    } else if sleeper.deadline <= current {
      sleeper.continuation.resume()
    } else {
      sleepers[id] = sleeper
    }
  }

  private func cancel(_ id: UUID) {
    lock.lock()
    let sleeper = sleepers.removeValue(forKey: id)
    lock.unlock()
    sleeper?.continuation.resume(throwing: CancellationError())
  }

  public func advance(by duration: Duration) {
    let due = lock.withLock { () -> [Sleeper] in
      current = current.advanced(by: duration)
      let due = sleepers.filter { $0.value.deadline <= current }
      for id in due.keys { sleepers[id] = nil }
      return Array(due.values)
    }
    for sleeper in due { sleeper.continuation.resume() }
  }
}
