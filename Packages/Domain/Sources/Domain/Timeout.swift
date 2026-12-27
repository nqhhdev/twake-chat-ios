public struct WaitTimeout: Error, Sendable {
  public init() {}
}

public func withTimeout<T: Sendable, C: Clock>(
  _ timeout: Duration, clock: C = ContinuousClock(),
  _ work: @escaping @Sendable () async throws -> T
) async throws -> T where C.Duration == Duration {
  let (answers, answer) = AsyncStream<Result<T, any Error>>.makeStream(
    bufferingPolicy: .bufferingOldest(1))
  let attempt = Task {
    do {
      answer.yield(.success(try await work()))
    } catch {
      answer.yield(.failure(error))
    }
  }
  let expiry = Task {
    try await clock.sleep(for: timeout)
    answer.yield(.failure(WaitTimeout()))
  }
  defer {
    answer.finish()
    expiry.cancel()
    attempt.cancel()
  }
  for await first in answers { return try first.get() }
  throw CancellationError()
}
