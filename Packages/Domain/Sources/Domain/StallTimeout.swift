import Foundation

public struct WentOffline: Error, Sendable {
  public init() {}
}

public func withStallTimeout<C: Clock>(
  stall: Duration, offline: Duration, total: Duration, step: Duration = .seconds(1),
  clock: C = ContinuousClock(),
  isOffline: @escaping @Sendable () async -> Bool,
  _ work: @escaping @Sendable (_ report: @escaping @Sendable (Int) -> Void) async throws -> Void
) async throws where C.Duration == Duration {
  let (answers, answer) = AsyncStream<Result<Void, any Error>>.makeStream(
    bufferingPolicy: .bufferingOldest(1))
  let furthest = Furthest()
  let attempt = Task {
    do {
      try await work { furthest.note($0) }
      answer.yield(.success(()))
    } catch {
      answer.yield(.failure(error))
    }
  }
  let watch = Task {
    var seen = furthest.count
    var stalled = Duration.zero
    var waited = Duration.zero
    var away = Duration.zero
    while stalled < stall, waited < total {
      try await clock.sleep(for: step)
      away = await isOffline() ? away + step : .zero
      if away >= offline { return answer.yield(.failure(WentOffline())) }
      waited += step
      stalled += step
      if furthest.count > seen {
        seen = furthest.count
        stalled = .zero
      }
    }
    return answer.yield(.failure(WaitTimeout()))
  }
  defer {
    answer.finish()
    watch.cancel()
    attempt.cancel()
  }
  for await first in answers { return try first.get() }
  throw CancellationError()
}

private final class Furthest: @unchecked Sendable {
  private let lock = NSLock()
  private var value = -1

  var count: Int { lock.withLock { value } }

  func note(_ count: Int) { lock.withLock { value = max(value, count) } }
}
