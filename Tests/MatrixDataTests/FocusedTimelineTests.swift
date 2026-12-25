import Domain
import Testing
import os

@testable import MatrixData

struct FocusedTimelineTests {
  @Test func theTimelineIsBuiltAroundTheEvent() {
    #expect(
      SDKFocusSource.configuration(on: "$target", showing: "$target").focus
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
      focus = try await ProxyFocusedTimeline.open(on: "$target", keys: FocusKeys()) { _ in made }
    }

    #expect(try await focus?.loadNewer() == false)
    #expect(try await focus?.loadNewer() == true)
    await focus?.close()
    focus = nil

    #expect(stops.count == 1)
    #expect(source == nil)
  }

  @Test func aTargetInAThreadIsRefused() async throws {
    let stops = Stops()

    let focus = try await ProxyFocusedTimeline.open(on: "$target", keys: FocusKeys()) { _ in
      FakeFocusSource(stops: stops, isOutsideThreads: false)
    }

    #expect(focus == nil)
    #expect(stops.count == 1)
  }

  @Test func openingAgainAsksForAnotherEventSoTheServerAnswersAgain() async throws {
    let keys = FocusKeys()
    let asked = Asked()
    let lists = [message("$a"), message("$target"), message("$b")]
    let build: @Sendable (String) async throws -> any FocusSource = { key in
      asked.note(key)
      return FakeFocusSource(stops: Stops(), list: lists)
    }

    for _ in 0..<3 {
      let focus = try await ProxyFocusedTimeline.open(on: "$target", keys: keys, build: build)
      var shown = focus?.items.makeAsyncIterator()
      _ = await shown?.next()
    }
    let fourth = try await ProxyFocusedTimeline.open(on: "$target", keys: keys, build: build)

    #expect(asked.keys == ["$target", "$a", "$b"])
    #expect(fourth == nil)
  }

  @Test func aFailedRequestDoesNotUseUpItsEvent() async {
    let keys = FocusKeys()

    await #expect(throws: TimelineError.network) {
      _ = try await ProxyFocusedTimeline.open(on: "$target", keys: keys) { _ in
        throw TimelineError.network
      }
    }

    #expect(keys.claim(for: "$target") == "$target")
  }

  private func message(_ eventId: String) -> TimelineItem {
    TimelineItem(
      id: eventId,
      kind: .message(
        TimelineMessage(
          eventId: eventId, senderId: "@a:x", senderName: "A", isOwn: false,
          date: .distantPast, body: .text("hello"))))
  }
}

private final class Asked: Sendable {
  private let asked = OSAllocatedUnfairLock<[String]>(initialState: [])

  var keys: [String] { asked.withLock { $0 } }

  func note(_ key: String) { asked.withLock { $0.append(key) } }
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

  private let list: [TimelineItem]

  init(stops: Stops, isOutsideThreads: Bool = true, list: [TimelineItem] = []) {
    self.list = list
    self.stops = stops
    outsideThreads = isOutsideThreads
  }

  func isOutsideThreads(_ eventId: String) async -> Bool { outsideThreads }

  func items() async throws -> AsyncStream<[TimelineItem]> {
    AsyncStream {
      $0.yield(list)
      $0.finish()
    }
  }

  func paginate(forwards: Bool) async throws -> Bool {
    pages += 1
    return forwards && pages == 2
  }

  func stop() async { stops.note() }
}
