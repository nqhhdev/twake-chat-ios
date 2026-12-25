import Domain
import Testing
import os

@testable import MatrixData

struct FocusedTimelineTests {
  @Test func theTimelineIsBuiltAroundTheEvent() {
    #expect(
      SDKFocusSource.configuration(on: "$target").focus
        == .event(
          eventId: "$target", numContextEvents: 30,
          threadMode: .automatic(hideThreadedEvents: true)))
  }

  @Test func pagesForwardToTheLiveEdgeAndIsReleasedOnClose() async throws {
    let stops = Stops()
    weak var source: FakeFocusSource?
    var focus: ProxyFocusedTimeline?
    do {
      let made = FakeFocusSource(stops: stops)
      source = made
      focus = try await ProxyFocusedTimeline.open(on: "$target", source: made)
    }

    #expect(try await focus?.loadNewer() == false)
    #expect(try await focus?.loadNewer() == true)
    await focus?.close()
    focus = nil

    #expect(stops.count == 1)
    #expect(source == nil)
  }

  @Test func aTargetInAThreadIsRefused() async {
    let source = FakeFocusSource(stops: Stops(), isOutsideThreads: false)

    await #expect(throws: TimelineError.requestFailed) {
      _ = try await ProxyFocusedTimeline.open(on: "$target", source: source)
    }
  }
}

private final class Stops: Sendable {
  private let stopped = OSAllocatedUnfairLock(initialState: 0)

  var count: Int { stopped.withLock { $0 } }

  func note() { stopped.withLock { $0 += 1 } }
}

private actor FakeFocusSource: FocusSource {
  private let stops: Stops
  private let outsideThreads: Bool
  private var pages = 0

  init(stops: Stops, isOutsideThreads: Bool = true) {
    self.stops = stops
    outsideThreads = isOutsideThreads
  }

  func isOutsideThreads(_ eventId: String) async throws -> Bool { outsideThreads }

  func items() async throws -> AsyncStream<[TimelineItem]> {
    AsyncStream { $0.finish() }
  }

  func paginate(forwards: Bool) async throws -> Bool {
    pages += 1
    return forwards && pages == 2
  }

  func stop() async { stops.note() }
}
