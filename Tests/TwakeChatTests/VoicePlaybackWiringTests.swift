import Foundation
import Testing
import UserNotifications

@testable import TwakeChat

@MainActor
struct VoicePlaybackWiringTests {
  @Test func theLockScreenNamesNobodyUnlessAppLockIsOffAndPreviewsAreShown() {
    #expect(!NowPlayingPrivacy.hidesDetails(appLockIsOn: false, previews: .always))
    #expect(!NowPlayingPrivacy.hidesDetails(appLockIsOn: false, previews: .whenAuthenticated))
    #expect(NowPlayingPrivacy.hidesDetails(appLockIsOn: true, previews: .always))
    #expect(NowPlayingPrivacy.hidesDetails(appLockIsOn: nil, previews: .always))
    #expect(NowPlayingPrivacy.hidesDetails(appLockIsOn: false, previews: .never))
  }

  @Test func playedMessagesAreKeptPerAccountAndRemovedAtSignOut() throws {
    let suite = "voice-331-\(UUID().uuidString)"
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    let first = PlayedVoiceDefaults(suiteName: suite) { "@first:x" }
    let second = PlayedVoiceDefaults(suiteName: suite) { "@second:x" }

    first.insert("$a")
    second.insert("$b")
    #expect(first.contains("$a"))
    #expect(!first.contains("$b"))

    PlayedVoiceDefaults.forget(userId: "@first:x", suiteName: suite)
    #expect(!first.contains("$a"))
    #expect(second.contains("$b"))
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
