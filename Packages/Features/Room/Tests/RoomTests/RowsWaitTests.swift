import Domain
import Foundation
import RoomTestSupport
import Testing

@testable import Room

private final class ManualClock: Clock, @unchecked Sendable {
  struct Instant: InstantProtocol {
    var offset: Duration
    func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
    func duration(to other: Instant) -> Duration { other.offset - offset }
    static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
  }

  private let fired: AsyncStream<Void>
  private let fire: AsyncStream<Void>.Continuation

  init() { (fired, fire) = AsyncStream<Void>.makeStream() }

  var now: Instant { Instant(offset: .zero) }
  var minimumResolution: Duration { .zero }

  func timeOut() { fire.yield() }

  func sleep(until deadline: Instant, tolerance: Duration?) async throws {
    for await _ in fired { return }
    throw CancellationError()
  }
}

@MainActor
struct RowsWaitTests {
  @Test func theWaitForRowsGivesUpWhenTheTimeIsUp() async {
    let viewModel = RoomViewModel(
      roomId: "!a:example.org", roomName: "A", repository: FakeTimelineRepository(),
      media: FakeMediaRepository())
    let clock = ManualClock()
    viewModel.rowsClock = clock
    clock.timeOut()
    await viewModel.waitForRows(after: viewModel.rowsGeneration, upTo: .seconds(1))
  }
}
