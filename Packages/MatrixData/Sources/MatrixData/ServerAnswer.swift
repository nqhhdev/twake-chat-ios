import Foundation

enum ServerAnswer {
  static let steps = 15

  struct Unanswered: Error {}

  static func wait(
    within limit: Duration, clock: any Clock<Duration> = ContinuousClock(),
    to request: @escaping @Sendable () async throws -> Void
  ) async throws {
    let answers = AsyncStream<Result<Void, any Error>>.makeStream(
      bufferingPolicy: .bufferingOldest(1))
    let attempt = Task {
      do {
        try await request()
        answers.continuation.yield(.success(()))
      } catch {
        answers.continuation.yield(.failure(error))
      }
    }
    let expiry = Task {
      for _ in 0..<steps { try await clock.sleep(for: limit / steps) }
      answers.continuation.yield(.failure(Unanswered()))
    }
    defer {
      expiry.cancel()
      attempt.cancel()
    }
    for await answer in answers.stream { return try answer.get() }
    throw Unanswered()
  }
}
