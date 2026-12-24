public struct WaitTimeout: Error, Sendable {
  public init() {}
}

public func withTimeout<T: Sendable, C: Clock>(
  _ timeout: Duration, clock: C = ContinuousClock(),
  _ work: @escaping @Sendable () async throws -> T
) async throws -> T where C.Duration == Duration {
  try await withThrowingTaskGroup(of: T.self) { group in
    group.addTask { try await work() }
    group.addTask {
      try await clock.sleep(for: timeout)
      throw WaitTimeout()
    }
    defer { group.cancelAll() }
    return try await group.next()!
  }
}
