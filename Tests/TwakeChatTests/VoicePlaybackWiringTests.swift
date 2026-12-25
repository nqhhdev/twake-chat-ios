import Domain
import Foundation
import Room
import Testing
import UserNotifications

@testable import TwakeChat

@MainActor
struct VoicePlaybackWiringTests {
  @Test func theLockScreenNamesNobodyUnlessAppLockIsOffAndPreviewsAreShown() {
    #expect(!NowPlayingPrivacy.hidesDetails(appLockIsOn: false, previews: .always))
    #expect(NowPlayingPrivacy.hidesDetails(appLockIsOn: false, previews: .whenAuthenticated))
    #expect(NowPlayingPrivacy.hidesDetails(appLockIsOn: true, previews: .always))
    #expect(NowPlayingPrivacy.hidesDetails(appLockIsOn: nil, previews: .always))
    #expect(NowPlayingPrivacy.hidesDetails(appLockIsOn: false, previews: .never))
  }

  @Test func theVoicePlayerAsksTheAppLockWhetherTheAppIsLocked() async throws {
    let suite = "voice-331-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(true, forKey: AppLock.enabledKey)
    let lock = AppLock(check: PassingOwnerCheck(), defaults: defaults)
    let center = CallCenter()
    center.hideVoiceDetails(whenTurningOn: lock)
    #expect(center.voicePlayer.isAppLocked())

    await lock.unlock()

    #expect(!center.voicePlayer.isAppLocked())
  }

  @Test func playedMessagesAreKeptPerAccountAndRemovedAtSignOut() throws {
    let suite = "voice-331-\(UUID().uuidString)"
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    let first = PlayedVoiceDefaults(suiteName: suite) { "@first:x" }
    let second = PlayedVoiceDefaults(suiteName: suite) { "@second:x" }

    first.insert("$a")
    second.insert("$b")
    #expect(first.ids() == ["$a"])

    PlayedVoiceDefaults.forget(userId: "@first:x", suiteName: suite)
    #expect(first.ids().isEmpty)
    #expect(second.ids() == ["$b"])
  }

  @Test func playingTheNextVoiceMessageIsOnByDefaultAndKept() {
    let suite = "voice-331-\(UUID().uuidString)"
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    let store = ChatDisplayDefaults(suiteName: suite)
    var settings = store.load()
    #expect(settings.playsNextVoiceMessage)

    settings.playsNextVoiceMessage = false
    store.save(settings)

    #expect(!store.load().playsNextVoiceMessage)
  }
}

private struct PassingOwnerCheck: DeviceOwnerCheck {
  func method() -> DeviceUnlockMethod? { .faceID }
  func authenticate(reason: String) async -> Bool { true }
}
