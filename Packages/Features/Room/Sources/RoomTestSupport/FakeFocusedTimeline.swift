import Domain
import os

public final class FakeFocusedTimeline: FocusedTimeline {
  private struct State {
    var olderPages = 0
    var newerPages = 0
    var closes = 0
    var reachesLiveEdge = false
  }

  public let items: AsyncStream<[TimelineItem]>
  private let continuation: AsyncStream<[TimelineItem]>.Continuation
  private let state = OSAllocatedUnfairLock(initialState: State())

  public init(_ first: [TimelineItem]) {
    (items, continuation) = AsyncStream<[TimelineItem]>.makeStream()
    continuation.yield(first)
  }

  public var olderPages: Int { state.withLock { $0.olderPages } }
  public var newerPages: Int { state.withLock { $0.newerPages } }
  public var closes: Int { state.withLock { $0.closes } }

  public var reachesLiveEdge: Bool {
    get { state.withLock { $0.reachesLiveEdge } }
    set { state.withLock { $0.reachesLiveEdge = newValue } }
  }

  public func publish(_ list: [TimelineItem]) {
    continuation.yield(list)
  }

  public func loadOlder() async throws(TimelineError) -> Bool {
    state.withLock { $0.olderPages += 1 }
    return false
  }

  public func loadNewer() async throws(TimelineError) -> Bool {
    state.withLock {
      $0.newerPages += 1
      return $0.reachesLiveEdge
    }
  }

  public func close() async {
    state.withLock { $0.closes += 1 }
    continuation.finish()
  }
}
