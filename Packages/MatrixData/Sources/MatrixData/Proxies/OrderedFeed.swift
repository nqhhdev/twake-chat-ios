import Domain

struct OrderedFeed<Payload: Sendable>: Sendable {
  private let input: AsyncStream<Payload>.Continuation
  private let consuming: Task<Void, Never>

  init(
    keeping policy: AsyncStream<Payload>.Continuation.BufferingPolicy,
    _ consume: @escaping @Sendable (Payload) async -> Void
  ) {
    let (payloads, input) = AsyncStream<Payload>.makeStream(bufferingPolicy: policy)
    self.input = input
    consuming = Task {
      for await payload in payloads {
        guard !Task.isCancelled else { break }
        await consume(payload)
      }
    }
  }

  func send(_ payload: Payload) {
    input.yield(payload)
  }

  func stop() {
    input.finish()
    consuming.cancel()
  }

  func finished() async {
    await consuming.value
  }
}

struct MemberNames: Sendable {
  private let clock: any Clock<Duration>
  private let lookup: @Sendable (String) async -> String?

  init(
    clock: any Clock<Duration> = ContinuousClock(),
    _ lookup: @escaping @Sendable (String) async -> String?
  ) {
    self.clock = clock
    self.lookup = lookup
  }

  func name(of userId: String) async -> String {
    let (found, answer) = AsyncStream<String?>.makeStream()
    let lookingUp = Task { [lookup] in
      answer.yield(await lookup(userId))
      answer.finish()
    }
    defer { lookingUp.cancel() }
    let name =
      await ValueWaiters<String?>.first(of: found, within: .seconds(2), clock: clock) ?? nil
    return name.flatMap { $0.isEmpty ? nil : $0 } ?? userId
  }
}
