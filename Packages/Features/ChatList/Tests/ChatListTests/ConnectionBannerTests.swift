import Domain
import DomainTestSupport
import Foundation
import Testing

@testable import ChatList

@MainActor
struct ConnectionBannerTests {
  private final class Clock {
    var now = ContinuousClock.now
    func advance(_ by: Duration) { now += by }
  }

  private final class Sleeps: @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [CheckedContinuation<Void, any Error>] = []
    private(set) var count = 0

    func waits() -> Int {
      lock.lock()
      defer { lock.unlock() }
      return count
    }

    func sleep(_ duration: Duration) async throws {
      try await withCheckedThrowingContinuation { continuation in
        lock.lock()
        count += 1
        waiters.append(continuation)
        lock.unlock()
      }
    }

    func release() {
      lock.lock()
      let pending = waiters
      waiters.removeAll()
      lock.unlock()
      for waiter in pending { waiter.resume() }
    }
  }

  @Test func theBannerFollowsSyncAndStaysHiddenForAShortGap() async {
    let clock = Clock()
    let sleeps = Sleeps()
    let sync = AsyncStream<SyncState>.makeStream()
    let paths = AsyncStream<Bool>.makeStream()
    let connectivity = Connectivity(
      syncStates: { sync.stream }, paths: paths.stream, clock: { clock.now },
      sleep: { try await sleeps.sleep($0) })
    let watching = Task { await connectivity.watch() }
    paths.continuation.yield(false)
    sync.continuation.yield(.running)
    await waitUntil { connectivity.revisions >= 1 }
    #expect(connectivity.banner == .hidden)
    sync.continuation.yield(.offline)
    await waitUntil { sleeps.waits() == 1 }
    #expect(connectivity.banner == .hidden)
    clock.advance(.seconds(2))
    sleeps.release()
    await waitUntil { connectivity.banner == .offline }
    sync.continuation.yield(.error)
    await waitUntil { connectivity.banner == .connecting }
    sync.continuation.yield(.running)
    await waitUntil { connectivity.banner == .hidden }
    #expect(connectivity.banner == .hidden)
    watching.cancel()
  }

  @Test func aBlipShorterThanTwoSecondsStaysHidden() async {
    let clock = Clock()
    let sleeps = Sleeps()
    let connectivity = Connectivity(
      paths: AsyncStream { $0.finish() }, clock: { clock.now },
      sleep: { try await sleeps.sleep($0) })
    connectivity.setSync(.running)
    connectivity.setSync(.error)
    await waitUntil { sleeps.waits() == 1 }
    #expect(connectivity.banner == .hidden)
    connectivity.setSync(.running)
    sleeps.release()
    await Task.yield()
    #expect(connectivity.banner == .hidden)
  }

  @Test func anOfflinePathHidesSyncConnecting() async {
    let clock = Clock()
    let sleeps = Sleeps()
    let connectivity = Connectivity(
      paths: AsyncStream { $0.finish() }, clock: { clock.now },
      sleep: { try await sleeps.sleep($0) })
    connectivity.setSync(.running)
    connectivity.setPathOffline(true)
    clock.advance(ConnectionBanner.revealDelay)
    await waitUntil { sleeps.waits() == 1 }
    sleeps.release()
    await waitUntil { connectivity.banner == .offline }
    #expect(connectivity.banner == .offline)
  }
}
