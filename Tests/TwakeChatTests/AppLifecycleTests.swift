import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import SwiftUI
import Testing

@testable import TwakeChat

/// Background and foreground: the banner rule for the chat on screen, and resume after a pause.
@MainActor
struct AppLifecycleTests {
  @Test func noBannerForTheChatOnScreen() {
    let push = PushCenter(repository: nil)
    #expect(push.showsBanner(forRoom: "!a:example.org"))
    push.openRoomId = "!a:example.org"
    #expect(!push.showsBanner(forRoom: "!a:example.org"))
    #expect(push.showsBanner(forRoom: "!b:example.org"))
    #expect(push.showsBanner(forRoom: nil))
  }

  private actor RecordingSync: SyncLifecycle {
    private(set) var calls: [String] = []
    func pauseSync() async { calls.append("pause") }
    func resumeSync() async { calls.append("resume") }
    func setSendQueueForeground(_ active: Bool) async {
      calls.append(active ? "foreground" : "background")
    }
  }

  private func paused(_ sync: RecordingSync) async -> AppLifecycle {
    let clock = TestClock()
    let lifecycle = AppLifecycle(sync: sync, push: PushCenter(repository: nil), clock: clock)
    lifecycle.isInBackground = { true }
    lifecycle.phaseChanged(to: .background)
    let grace = lifecycle.pausing
    clock.advance(by: AppLifecycle.gracePeriod)
    await grace?.value
    await lifecycle.pauseWork?.value
    return lifecycle
  }

  private func syncCalls(_ sync: RecordingSync) async -> [String] {
    await sync.calls.filter { $0 == "pause" || $0 == "resume" }
  }

  @Test func ringsShareOneResumeAndTheLastReleasePausesAgain() async {
    let sync = RecordingSync()
    let lifecycle = await paused(sync)
    let before = await syncCalls(sync).count
    await lifecycle.holdSync()
    await lifecycle.holdSync()
    await lifecycle.releaseSync()
    #expect(await syncCalls(sync).dropFirst(before).allSatisfy { $0 == "resume" })
    await lifecycle.releaseSync()
    #expect(await syncCalls(sync).last == "pause")
  }

  @Test func aCallKeepsSyncRunningUntilItEnds() async {
    let sync = RecordingSync()
    let lifecycle = await paused(sync)
    var inCall = true
    lifecycle.isSyncNeeded = { inCall }
    await lifecycle.holdSync()
    await lifecycle.releaseSync()
    #expect(await syncCalls(sync).last == "resume")
    inCall = false
    await lifecycle.settleSync()
    #expect(await syncCalls(sync).last == "pause")
  }

  @Test func comingToTheForegroundDuringARingKeepsSyncRunning() async {
    let sync = RecordingSync()
    let lifecycle = await paused(sync)
    await lifecycle.holdSync()
    lifecycle.isInBackground = { false }
    lifecycle.phaseChanged(to: .active)
    await lifecycle.releaseSync()
    #expect(await syncCalls(sync).last == "resume")
  }

  @Test func aStoppedLifecycleIsNeverResumed() async {
    let sync = RecordingSync()
    let lifecycle = AppLifecycle(sync: sync, push: PushCenter(repository: nil))
    await lifecycle.stop()
    await lifecycle.holdSync()
    #expect(await syncCalls(sync) == ["pause"])
  }

  @Test func comingBackWithoutAPauseDoesNotResume() async {
    let sync = RecordingSync()
    let lifecycle = AppLifecycle(sync: sync, push: PushCenter(repository: nil))
    lifecycle.phaseChanged(to: .active)
    await waitUntil { await sync.calls.contains("foreground") }
    for _ in 0..<50 { await Task.yield() }
    #expect(await sync.calls == ["foreground"])
  }

  @Test func aCountThatIsNotKnownYetLeavesTheBadge() {
    let lifecycle = AppLifecycle(sync: nil, push: PushCenter(repository: nil))
    var recorded: [Int] = []
    lifecycle.badgeTotal = {
      recorded.append($0)
      return $0
    }
    lifecycle.phaseChanged(to: .background)
    #expect(recorded.isEmpty)
  }
}
