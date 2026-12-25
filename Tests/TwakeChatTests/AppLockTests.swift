import AppShared
import Domain
import DomainTestSupport
import Foundation
import SwiftUI
import Testing
import UIKit

@testable import TwakeChat

/// The app lock: when it locks, when it asks, and that changing it needs the owner.
@MainActor
struct AppLockTests {
  /// Face ID that passes or fails as the test says, counting its prompts.
  private final class FakeCheck: DeviceOwnerCheck, @unchecked Sendable {
    var available: DeviceUnlockMethod? = .faceID
    var passes = true
    var prompts = 0
    func method() -> DeviceUnlockMethod? { available }
    func authenticate(reason: String) async -> Bool {
      prompts += 1
      return passes
    }
  }

  private let suite = "AppLockTests-\(UUID().uuidString)"

  private func lock(_ check: FakeCheck, enabled: Bool) -> AppLock {
    let defaults = UserDefaults(suiteName: suite)!
    defaults.set(enabled, forKey: AppLock.enabledKey)
    return AppLock(check: check, defaults: defaults)
  }

  private func settle() async {
    for _ in 0..<20 { await Task.yield() }
  }

  private func mirrored(_ check: FakeCheck, stored: Bool?) -> (AppLock, SharedAppLock) {
    let defaults = UserDefaults(suiteName: suite)!
    if let stored { defaults.set(stored, forKey: AppLock.enabledKey) }
    let shared = SharedAppLock(suiteName: suite + ".shared")
    return (AppLock(check: check, defaults: defaults, shared: shared), shared)
  }

  private func forget() {
    UserDefaults().removePersistentDomain(forName: suite)
    UserDefaults().removePersistentDomain(forName: suite + ".shared")
  }

  @MainActor private final class Phone {
    var isUnlocked = false
    let notifications = NotificationCenter()

    func unlockForTheFirstTime() {
      isUnlocked = true
      notifications.post(
        name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
    }
  }

  private func startedUnreadable(_ check: FakeCheck, _ phone: Phone) -> (AppLock, SharedAppLock) {
    let shared = SharedAppLock(suiteName: suite + ".shared")
    let lock = AppLock(
      check: check, defaults: UserDefaults(suiteName: suite)!, shared: shared,
      isProtectedDataAvailable: { phone.isUnlocked }, notifications: phone.notifications)
    return (lock, shared)
  }

  private func becomeReadable(_ stored: Bool?) {
    if let stored { UserDefaults(suiteName: suite)!.set(stored, forKey: AppLock.enabledKey) }
  }

  @Test func storedOnReadLaterStaysLockedAndAsksOnce() async {
    defer { forget() }
    let check = FakeCheck()
    check.passes = false
    let phone = Phone()
    let (lock, shared) = startedUnreadable(check, phone)
    lock.phaseChanged(to: .background)
    #expect(lock.isLocked)
    #expect(shared.isEnabled == nil)
    becomeReadable(true)
    phone.unlockForTheFirstTime()
    #expect(lock.isLocked && lock.isEnabled)
    #expect(shared.isEnabled == true)
    #expect(check.prompts == 0)
    lock.phaseChanged(to: .active)
    await waitUntil { check.prompts == 1 && !lock.isUnlocking }
    lock.phaseChanged(to: .inactive)
    lock.phaseChanged(to: .active)
    await settle()
    #expect(check.prompts == 1)
    #expect(lock.isLocked)
  }

  @Test func readableOnlyOnScreenItAsksOnce() async {
    defer { forget() }
    let check = FakeCheck()
    check.passes = false
    let (lock, _) = startedUnreadable(check, Phone())
    becomeReadable(true)
    lock.phaseChanged(to: .active)
    await waitUntil { check.prompts == 1 && !lock.isUnlocking }
    await settle()
    #expect(check.prompts == 1)
    #expect(lock.isLocked)
  }

  @Test(arguments: [false, nil] as [Bool?])
  func offOrNeverSetReadLaterOpensTheAppAndRunsWhatWaited(stored: Bool?) async {
    defer { forget() }
    let check = FakeCheck()
    let phone = Phone()
    let (lock, shared) = startedUnreadable(check, phone)
    var answers: [Bool] = []
    lock.afterUnlock { answers.append($0) }
    #expect(lock.isLocked && answers.isEmpty)
    becomeReadable(stored)
    phone.unlockForTheFirstTime()
    #expect(!lock.isLocked && !lock.isCovered && !lock.isEnabled)
    #expect(answers == [true])
    #expect(shared.isEnabled == stored)
    lock.phaseChanged(to: .active)
    await settle()
    #expect(check.prompts == 0)
    #expect(shared.isEnabled == false)
  }

  @Test func neverSetOnAnUnlockedPhoneIsOpenOnceLaunched() {
    defer { forget() }
    let phone = Phone()
    let (lock, _) = startedUnreadable(FakeCheck(), phone)
    phone.isUnlocked = true
    phone.notifications.post(name: UIApplication.didFinishLaunchingNotification, object: nil)
    #expect(!lock.isLocked)
  }

  @Test func aValueThatShowsUpAfterNoneWasFoundLocksOnTheNextActive() async {
    defer { forget() }
    let check = FakeCheck()
    check.passes = false
    let phone = Phone()
    let (lock, shared) = startedUnreadable(check, phone)
    phone.unlockForTheFirstTime()
    #expect(!lock.isLocked)
    becomeReadable(true)
    lock.phaseChanged(to: .active)
    #expect(lock.isLocked && lock.isEnabled)
    #expect(shared.isEnabled == true)
    await waitUntil { check.prompts == 1 && !lock.isUnlocking }
    await settle()
    #expect(check.prompts == 1)
  }

  @Test func whileUnknownNothingIsAskedOrStored() async {
    defer { forget() }
    let check = FakeCheck()
    check.available = nil
    let (lock, shared) = startedUnreadable(check, Phone())
    var answers: [Bool] = []
    lock.afterUnlock { answers.append($0) }
    lock.phaseChanged(to: .active)
    await lock.unlock()
    #expect(await lock.setEnabled(false) == false)
    #expect(lock.isLocked && lock.isEnabled)
    #expect(answers.isEmpty)
    #expect(check.prompts == 0)
    #expect(UserDefaults(suiteName: suite)!.object(forKey: AppLock.enabledKey) == nil)
    #expect(shared.isEnabled == nil)
  }

  @Test(arguments: [true, false])
  func atStartTheExtensionIsToldWhetherTheLockIsOn(stored: Bool) {
    defer { forget() }
    let (_, shared) = mirrored(FakeCheck(), stored: stored)
    #expect(shared.isEnabled == stored)
  }

  @Test func aStartThatCannotReadTheValueDoesNotSayOff() {
    defer { forget() }
    let (_, shared) = mirrored(FakeCheck(), stored: nil)
    #expect(shared.isEnabled == nil)
  }

  @Test func onceActiveTheExtensionIsToldTheValueReadThen() {
    defer { forget() }
    let (lock, shared) = mirrored(FakeCheck(), stored: nil)
    UserDefaults(suiteName: suite)!.set(true, forKey: AppLock.enabledKey)
    lock.phaseChanged(to: .active)
    #expect(shared.isEnabled == true)
  }

  @Test func turningTheLockOnAndOffTellsTheExtension() async {
    defer { forget() }
    let (lock, shared) = mirrored(FakeCheck(), stored: false)
    await lock.setEnabled(true)
    #expect(shared.isEnabled == true)
    await lock.setEnabled(false)
    #expect(shared.isEnabled == false)
  }

  @Test func offItNeitherLocksNorCovers() async {
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    let check = FakeCheck()
    let lock = lock(check, enabled: false)
    lock.phaseChanged(to: .background)
    lock.phaseChanged(to: .active)
    await settle()
    #expect(!lock.isLocked && !lock.isCovered)
    #expect(check.prompts == 0)
  }

  @Test func onItLocksAtLaunchAndAsksOnceActive() async {
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    let check = FakeCheck()
    let lock = lock(check, enabled: true)
    #expect(lock.isLocked)
    lock.phaseChanged(to: .active)
    await waitUntil { !lock.isLocked && !lock.isUnlocking }
    #expect(check.prompts == 1)
    #expect(!lock.isLocked)
  }

  @Test func goingToTheBackgroundLocksAndCovers() async {
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    let check = FakeCheck()
    let lock = lock(check, enabled: true)
    lock.phaseChanged(to: .active)
    await waitUntil { !lock.isLocked && !lock.isUnlocking }
    lock.phaseChanged(to: .inactive)
    #expect(lock.isCovered && !lock.isLocked)
    lock.phaseChanged(to: .background)
    #expect(lock.isCovered && lock.isLocked)
    lock.phaseChanged(to: .active)
    await waitUntil { !lock.isLocked && !lock.isUnlocking }
    #expect(check.prompts == 2)
    #expect(!lock.isCovered && !lock.isLocked)
  }

  @Test func aFailedTryStaysLockedAndDoesNotAskAgainByItself() async {
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    let check = FakeCheck()
    check.passes = false
    let lock = lock(check, enabled: true)
    lock.phaseChanged(to: .active)
    await waitUntil { check.prompts == 1 && !lock.isUnlocking }
    // The system prompt made the app inactive; coming back active must not prompt again.
    lock.phaseChanged(to: .inactive)
    lock.phaseChanged(to: .active)
    await settle()
    #expect(check.prompts == 1)
    #expect(lock.isLocked)
    check.passes = true
    await lock.unlock()
    #expect(!lock.isLocked)
  }

  @Test func changingItNeedsTheOwner() async {
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    let check = FakeCheck()
    let lock = lock(check, enabled: false)
    check.passes = false
    #expect(await lock.setEnabled(true) == false)
    #expect(!lock.isEnabled)
    check.passes = true
    #expect(await lock.setEnabled(true))
    #expect(lock.isEnabled)
    #expect(UserDefaults(suiteName: suite)!.bool(forKey: AppLock.enabledKey))
  }

  @Test func withoutAPasscodeItCannotBeTurnedOnAndALockedAppOpens() async {
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    let check = FakeCheck()
    check.available = nil
    let off = lock(check, enabled: false)
    #expect(await off.setEnabled(true) == false)
    let on = lock(check, enabled: true)
    await on.unlock()
    #expect(!on.isLocked && !on.isEnabled)
    #expect(check.prompts == 0)
  }
}
