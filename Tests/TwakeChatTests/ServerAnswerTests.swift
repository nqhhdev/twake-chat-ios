import Foundation
import Testing
import os

@testable import MatrixData

struct ServerAnswerTests {
  @Test func theLimitIsCountedInStepsOfTheRunningApp() async {
    let clock = SteppingClock()

    await #expect(throws: ServerAnswer.Unanswered.self) {
      try await ServerAnswer.wait(within: ClientProxy.logoutAnswerLimit, clock: clock) {
        try await Task.sleep(for: .seconds(3600))
      }
    }

    let step = ClientProxy.logoutAnswerLimit / ServerAnswer.steps
    #expect(clock.sleeps.count > 1)
    #expect(clock.sleeps == Array(repeating: step, count: ServerAnswer.steps))
  }

  @Test func removingThePusherAndSigningOutShareFifteenSeconds() {
    #expect(PusherProxy.removalLimit + ClientProxy.logoutAnswerLimit == .seconds(15))
  }

  @Test func anAnswerInTimeIsPassedOn() async throws {
    try await ServerAnswer.wait(within: .seconds(3600)) {}
  }
}

final class SteppingClock: Clock, Sendable {
  struct Instant: InstantProtocol {
    var offset: Duration

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.offset < rhs.offset }

    func advanced(by duration: Duration) -> Self { Self(offset: offset + duration) }

    func duration(to other: Self) -> Duration { other.offset - offset }
  }

  private let slept = OSAllocatedUnfairLock<[Duration]>(initialState: [])
  private let beforeExpiry: @Sendable () async -> Void

  init(beforeExpiry: @escaping @Sendable () async -> Void = {}) {
    self.beforeExpiry = beforeExpiry
  }

  var sleeps: [Duration] { slept.withLock { $0 } }
  var now: Instant { Instant(offset: sleeps.reduce(.zero, +)) }
  var minimumResolution: Duration { .zero }

  func sleep(until deadline: Instant, tolerance: Duration?) async throws {
    if sleeps.isEmpty { await beforeExpiry() }
    let step = now.duration(to: deadline)
    slept.withLock { $0.append(step) }
  }
}
