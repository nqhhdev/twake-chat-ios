import AppShared
import Authentication
import AuthenticationTestSupport
import ChatList
import DesignSystem
import Domain
import Foundation
import RoomTestSupport
import Testing

@testable import Room
@testable import TwakeChat

@MainActor
struct VoicePlaybackAccountTests {
  private final class Playback: VoicePlayback {
    var currentTime: TimeInterval = 0
    var duration: TimeInterval = 10
    var rate: Float = 1
    var onFinished: (@MainActor () -> Void)?
    var onFailed: (@MainActor () -> Void)?
    func play() -> Bool { true }
    func pause() {}
    func stop() {}
  }

  private final class Screen: NowPlayingPresenting {
    private(set) var title: String?

    func show(_ info: NowPlayingInfo, onCommand: @escaping @MainActor (NowPlayingCommand) -> Void) {
      title = info.title
    }

    func clear() { title = nil }
  }

  private final class Check: DeviceOwnerCheck, @unchecked Sendable {
    func method() -> DeviceUnlockMethod? { .faceID }
    func authenticate(reason: String) async -> Bool { true }
  }

  private let folder = FileManager.default.temporaryDirectory.appending(
    path: "voice-331-\(UUID().uuidString)", directoryHint: .isDirectory)

  private func playing(_ center: CallCenter) async {
    center.voicePlayer.makePlayback = { _ in Playback() }
    let track = VoiceTrack(
      id: "$a", roomId: "!a", senderName: "Alice", roomName: "Team",
      load: { DownloadedMedia(url: URL(filePath: "/dev/null")) })
    _ = await center.voicePlayer.toggle(track, rate: 1)
    await center.voicePlayer.describing?.value
  }

  private func accounts(_ center: CallCenter) -> AccountsCoordinator {
    AccountsCoordinator(
      registry: AccountRegistry(containerURL: folder), legacyUserId: "@alice:a",
      inbox: SharedInbox(root: folder.appending(path: "Inbox", directoryHint: .isDirectory)),
      callCenter: center,
      callSystem: CallKitReporter(provider: FakeCallProvider(), clock: TestClock()),
      temporaryFiles: TemporaryFiles(root: folder.appending(path: "Temporary")),
      storedWebData: { [] }, removeWebData: { _ in }, messageTexts: MessageTextCache(),
      images: DecodedImageCache(),
      makeRoot: { [folder] _, _ in
        RootCoordinator(
          repository: FakeAuthenticationRepository(),
          signInConfiguration: SignInConfiguration(
            registrationURL: nil, workplaceHomeserver: nil, defaultHomeserver: nil,
            privacyURL: URL(string: "https://twake.app/policy")!),
          webAuthenticator: ClosedWebAuthenticator(),
          shares: ShareCenter(
            inbox: SharedInbox(root: folder.appending(path: "Share", directoryHint: .isDirectory))))
      })
  }

  @Test func signingOutStopsTheVoiceMessage() async {
    defer { try? FileManager.default.removeItem(at: folder) }
    let center = CallCenter()
    let accounts = accounts(center)
    await playing(center)

    await accounts.sessionChanged(.signedOut(userId: "@alice:a"), in: .legacy)

    #expect(!center.voicePlayer.isActive)
  }

  @Test func switchingAccountStopsTheVoiceMessage() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let center = CallCenter()
    let accounts = accounts(center)
    accounts.startAddingAccount()
    let slot = try #require(accounts.addingSlot)
    await accounts.sessionChanged(.signedIn(userId: "@bob:b"), in: slot)
    await playing(center)

    await accounts.switchTo(userId: "@alice:a")

    #expect(!center.voicePlayer.isActive)
  }

  @Test func theAppsCallCenterHidesTheShownNameWhenAppLockIsTurnedOn() async throws {
    let suite = "voice-331-\(UUID().uuidString)"
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.set(false, forKey: AppLock.enabledKey)
    let lock = AppLock(check: Check(), defaults: defaults)
    let center = AppComposition(
      registry: AccountRegistry(containerURL: folder), accessGroup: "", appLock: lock,
      badges: nil, calls: nil
    ).callCenter()
    let screen = Screen()
    center.voicePlayer.nowPlaying = screen
    center.voicePlayer.background = nil
    center.voicePlayer.history = PlayedVoiceDefaults(suiteName: suite) { nil }
    center.voicePlayer.hidesDetails = { lock.isEnabled }
    await playing(center)
    #expect(screen.title == "Alice")

    #expect(await lock.setEnabled(true))

    #expect(screen.title != "Alice")
    center.voicePlayer.stop()
  }
}
