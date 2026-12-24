import Foundation
import Testing
import os

public func waitUntil(
  within limit: Duration = .seconds(240), isolation: isolated (any Actor)? = #isolation,
  ignoringCancellation: Bool = false, sourceLocation: SourceLocation = #_sourceLocation,
  _ condition: () async -> Bool
) async {
  let deadline = ContinuousClock.now + limit
  var checks = 0
  while true {
    let isCancelled = Task.isCancelled && !ignoringCancellation
    let isOver = isCancelled || ContinuousClock.now >= deadline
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
