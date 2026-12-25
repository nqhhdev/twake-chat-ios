import Foundation
import Testing
import os

public struct RunningTime: Sendable {
  public static let longestStep: Duration = .seconds(1)

  public private(set) var elapsed: Duration = .zero
  private var last: ContinuousClock.Instant

  public init(from start: ContinuousClock.Instant) {
    last = start
  }

  public mutating func advance(to now: ContinuousClock.Instant) {
    elapsed += min(now - last, Self.longestStep)
    last = now
  }
}

public func waitUntil(
  within limit: Duration = .seconds(240), isolation: isolated (any Actor)? = #isolation,
  ignoringCancellation: Bool = false,
  now: @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
  sourceLocation: SourceLocation = #_sourceLocation, _ condition: () async -> Bool
) async {
  var waited = RunningTime(from: now())
  var checks = 0
  while true {
    let isCancelled = Task.isCancelled && !ignoringCancellation
    waited.advance(to: now())
    let isOver = isCancelled || waited.elapsed >= limit
    if await condition() { return }
    if isOver {
      Issue.record(
        "gave up waiting: the condition is still false after \(limit) or the test was cancelled",
        sourceLocation: sourceLocation)
      return
    }
    checks += 1
    if checks < 1000 {
      await Task.yield()
    } else {
      await withCheckedContinuation { continuation in
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(10)) {
          continuation.resume()
        }
      }
    }
  }
}

@discardableResult
public func waitForValue<Value: Sendable>(
  within limit: Duration = .seconds(240), sourceLocation: SourceLocation = #_sourceLocation,
  of work: @escaping @Sendable () async -> Value
) async -> Value? {
  let result = OSAllocatedUnfairLock<Value?>(initialState: nil)
  let task = Task {
    let value = await work()
    result.withLock { $0 = value }
  }
  defer { task.cancel() }
  await waitUntil(within: limit, sourceLocation: sourceLocation) { result.withLock { $0 != nil } }
  return result.withLock { $0 }
}
