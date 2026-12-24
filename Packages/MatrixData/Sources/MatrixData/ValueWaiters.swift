import Domain

struct ValueWaiters<Value: Sendable> {
  private var waiting: [AsyncStream<Value>.Continuation] = []

  mutating func values(current: Value?) -> AsyncStream<Value> {
    let (stream, continuation) = AsyncStream<Value>.makeStream()
    if let current {
      continuation.yield(current)
      continuation.finish()
    } else {
      waiting.append(continuation)
    }
    return stream
  }

  mutating func publish(_ value: Value) {
    for continuation in waiting {
      continuation.yield(value)
      continuation.finish()
    }
    waiting = []
  }

  static func first<C: Clock>(
    of values: AsyncStream<Value>, within timeout: Duration, clock: C
  ) async -> Value? where C.Duration == Duration {
    try? await withTimeout(timeout, clock: clock) {
      var iterator = values.makeAsyncIterator()
      return await iterator.next()
    } ?? nil
  }
}
