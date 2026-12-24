import Testing

public func waitUntil(
  within limit: Duration = .seconds(30), isolation: isolated (any Actor)? = #isolation,
  sourceLocation: SourceLocation = #_sourceLocation, _ condition: () async -> Bool
) async {
  let deadline = ContinuousClock.now + limit
  while !(await condition()) {
    guard ContinuousClock.now < deadline, !Task.isCancelled else {
      Issue.record(
        "gave up waiting: the condition is still false after \(limit) or the test was cancelled",
        sourceLocation: sourceLocation)
      return
    }
    await Task.yield()
  }
}
