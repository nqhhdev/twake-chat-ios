import Domain
import SwiftUI
import UIKit
import UserNotifications

/// The app's life in the background and foreground. Going to the background, sync keeps running for a short grace period
/// (a background task, so a message being sent finishes) and is then paused; the app icon badge shows the unread count.
/// Coming back, sync resumes at once and the device token is refreshed. Without a lifecycle (tests), it does nothing.
@MainActor
final class AppLifecycle {
  /// How long sync keeps running once the app leaves the screen.
  static let gracePeriod: Duration = .seconds(20)

  private let sync: (any SyncLifecycle)?
  private let push: PushCenter
  /// The unread messages of all chats, for the badge.
  var unreadCount: () -> Int = { 0 }
  var badgeTotal: (Int) -> Int = { $0 }
  private(set) var pausing: Task<Void, Never>?
  private(set) var pauseWork: Task<Void, Never>?
  private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
  private var isPaused = false
  private var isStopped = false
  private var holds = 0
  private var syncWork: Task<Void, Never>?
  private let clock: any Clock<Duration>
  var isSyncNeeded: () -> Bool = { false }
  var isInBackground: () -> Bool = { UIApplication.shared.applicationState == .background }

  init(
    sync: (any SyncLifecycle)?, push: PushCenter,
    clock: any Clock<Duration> = ContinuousClock()
  ) {
    self.sync = sync
    self.push = push
    self.clock = clock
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
      Task { await sync?.setSendQueueForeground(true) }
      enterForeground()
    case .background:
      Task { await sync?.setSendQueueForeground(false) }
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
    guard sync != nil, pausing == nil else { return }
    backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Sync") { [weak self] in
      MainActor.assumeIsolated { self?.pauseNow() }
    }
    pausing = clock.after(Self.gracePeriod) { [weak self] in
      self?.pauseNow()
    }
  }

  func stop() async {
    pausing?.cancel()
    pausing = nil
    endBackgroundTask()
    isPaused = true
    isStopped = true
    await syncing { await self.sync?.pauseSync() }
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
      endBackgroundTask()
    }
  }

  private func endBackgroundTask() {
    guard backgroundTask != .invalid else { return }
    UIApplication.shared.endBackgroundTask(backgroundTask)
    backgroundTask = .invalid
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
