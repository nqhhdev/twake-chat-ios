import Domain
import SwiftUI
import UIKit
import UserNotifications

@MainActor
final class AppLifecycle {
  /// How long sync keeps running once the app leaves the screen.
  static let gracePeriod: Duration = .seconds(20)
  static let sendSettleDelay: Duration = .seconds(1)

  private let sync: (any SyncLifecycle)?
  private let push: PushCenter
  /// The unread messages of all chats, for the badge.
  var unreadCount: () -> Int = { 0 }
  var badgeTotal: (Int) -> Int = { $0 }
  private(set) var pausing: Task<Void, Never>?
  private(set) var pauseWork: Task<Void, Never>?
  let continuedSends: ContinuedSends
  private var endAssertion: (@MainActor @Sendable () -> Void)?
  private var draining: Task<Void, Never>?
  private var backgroundGeneration = 0
  private var isPaused = false
  private var isStopped = false
  private var holds = 0
  private var syncWork: Task<Void, Never>?
  private let clock: any Clock<Duration>
  private let assertions: any BackgroundAssertions
  var isSyncNeeded: () -> Bool = { false }
  var isInBackground: () -> Bool = { UIApplication.shared.applicationState == .background }

  init(
    sync: (any SyncLifecycle)?, push: PushCenter,
    clock: any Clock<Duration> = ContinuousClock(),
    assertions: any BackgroundAssertions = SystemBackgroundAssertions(),
    continuedTasks: (any ContinuedTaskScheduling)? = nil
  ) {
    self.sync = sync
    self.push = push
    self.clock = clock
    self.assertions = assertions
    continuedSends = ContinuedSends(sync: sync, tasks: continuedTasks, clock: clock)
    continuedSends.ended = { [weak self] in
      Task { await self?.continuedSendEnded() }
    }
  }

  private func continuedSendEnded() async {
    guard endAssertion == nil, isPaused, !isStopped, isInBackground() else { return }
    let generation = backgroundGeneration
    await syncing {
      guard generation == self.backgroundGeneration, self.holds == 0, !self.isSyncNeeded(),
        !self.continuedSends.isContinuing
      else { return }
      await self.sync?.setSendQueueForeground(false)
    }
  }

  func holdSync() async {
    guard !isStopped else { return }
    holds += 1
    await syncing { [weak self] in
      guard let self, isPaused, !isStopped else { return }
      await sync?.resumeSync()
    }
  }

  func releaseSync() async {
    holds -= 1
    await settleSync()
  }

  func settleSync() async {
    await syncing { [weak self] in
      guard let self, !isStopped, holds == 0, !isSyncNeeded() else { return }
      guard isPaused || (pausing == nil && isInBackground()) else { return }
      isPaused = true
      await sync?.pauseSync()
    }
  }

  private func syncing(_ work: @escaping @MainActor () async -> Void) async {
    let previous = syncWork
    let next = Task { @MainActor in
      await previous?.value
      await work()
    }
    syncWork = next
    await next.value
  }

  func phaseChanged(to phase: ScenePhase) {
    switch phase {
    case .active:
      enterForeground()
      Task { await syncing { await self.sync?.setSendQueueForeground(true) } }
    case .background:
      enterBackground()
    default: break
    }
  }

  private func enterForeground() {
    pausing?.cancel()
    pausing = nil
    endBackgroundTask()
    if isPaused {
      isPaused = false
      Task { await syncing { await self.sync?.resumeSync() } }
    }
    // A token can change between launches; asking again re-registers the pusher with the current one.
    Task { await push.refreshToken() }
  }

  private func enterBackground() {
    Task { try? await UNUserNotificationCenter.current().setBadgeCount(badgeTotal(unreadCount())) }
    guard let sync, pausing == nil else { return }
    endBackgroundTask()
    endAssertion = assertions.begin("Sync") { [weak self] in
      await self?.assertionExpired()
    }
    pausing = clock.after(Self.gracePeriod) { [weak self] in
      self?.graceEnded(sync)
    }
  }

  func stop() async {
    pausing?.cancel()
    pausing = nil
    endBackgroundTask()
    isPaused = true
    isStopped = true
    continuedSends.end()
    await syncing { await self.sync?.pauseSync() }
  }

  private func graceEnded(_ sync: any SyncLifecycle) {
    pauseNow()
    let generation = backgroundGeneration
    draining = Task { @MainActor [weak self] in
      await self?.pauseWork?.value
      await self?.sendsDrained(sync)
      guard !Task.isCancelled else { return }
      await self?.finishBackground(generation)
    }
  }

  private func sendsDrained(_ sync: any SyncLifecycle) async {
    var wasSending = false
    while !Task.isCancelled {
      for await count in await sync.pendingSendCounts() {
        guard count > 0 else { break }
        wasSending = true
      }
      guard wasSending, !Task.isCancelled else { return }
      try? await clock.sleep(for: Self.sendSettleDelay)
      var latest = 0
      for await count in await sync.pendingSendCounts() {
        latest = count
        break
      }
      if latest == 0 { return }
    }
  }

  private func assertionExpired() async {
    draining?.cancel()
    let generation = backgroundGeneration
    pauseNow()
    await pauseWork?.value
    await finishBackground(generation)
  }

  private func finishBackground(_ generation: Int) async {
    guard generation == backgroundGeneration else { return }
    let end = endAssertion
    endAssertion = nil
    await syncing {
      guard generation == self.backgroundGeneration, self.holds == 0, !self.isSyncNeeded(),
        !self.continuedSends.isContinuing
      else { return }
      await self.sync?.setSendQueueForeground(false)
    }
    end?()
  }

  private func pauseNow() {
    pausing?.cancel()
    pausing = nil
    guard !isPaused else { return }
    isPaused = true
    pauseWork = Task {
      await syncing {
        guard self.isPaused, self.holds == 0, !self.isSyncNeeded() else { return }
        await self.sync?.pauseSync()
      }
    }
  }

  private func endBackgroundTask() {
    backgroundGeneration += 1
    draining?.cancel()
    draining = nil
    endAssertion?()
    endAssertion = nil
  }
}

struct SystemBackgroundAssertions: BackgroundAssertions {
  @MainActor func begin(_ name: String) -> @MainActor @Sendable () -> Void {
    let assertion = BackgroundAssertion(name)
    return { assertion.end() }
  }

  @MainActor func begin(
    _ name: String, expired: @escaping @MainActor @Sendable () async -> Void
  ) -> @MainActor @Sendable () -> Void {
    let assertion = BackgroundAssertion(name, expired: expired)
    return { assertion.end() }
  }
}

@MainActor
private final class BackgroundAssertion {
  private var task = UIBackgroundTaskIdentifier.invalid

  init(_ name: String, expired: (@MainActor @Sendable () async -> Void)? = nil) {
    task = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
      MainActor.assumeIsolated {
        guard let expired else {
          self?.end()
          return
        }
        Task { @MainActor in
          await expired()
          self?.end()
        }
      }
    }
  }

  func end() {
    guard task != .invalid else { return }
    UIApplication.shared.endBackgroundTask(task)
    task = .invalid
  }
}
