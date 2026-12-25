import AppShared
import Authentication
import AuthenticationTestSupport
import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import SwiftUI
import Testing
import UIKit

@testable import Room
@testable import TwakeChat

extension CallWindowTests {
  @MainActor
  struct LockWindowTests {
    private final class FakeCheck: DeviceOwnerCheck, @unchecked Sendable {
      func method() -> DeviceUnlockMethod? { .faceID }
      func authenticate(reason: String) async -> Bool { true }
    }

    private struct Screen {
      let scene: UIWindowScene
      let lock: AppLock
      let window: UIWindow
      let sheet: UIViewController
      let field: UITextField
      let notifications: NotificationCenter
      let previousKey: UIWindow?
      let suite: String

      @MainActor func tearDown() {
        lock.windows.detach()
        window.rootViewController?.dismiss(animated: false)
        window.isHidden = true
        previousKey?.makeKey()
        UserDefaults().removePersistentDomain(forName: suite)
      }
    }

    private func unlockedScreenWithASheet() async throws -> Screen {
      let scene = try #require(
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let suite = "LockWindowTests-\(UUID().uuidString)"
      let defaults = try #require(UserDefaults(suiteName: suite))
      defaults.set(true, forKey: AppLock.enabledKey)
      let notifications = NotificationCenter()
      let lock = AppLock(check: FakeCheck(), defaults: defaults, notifications: notifications)
      await lock.unlock()

      let previousKey = scene.keyWindow
      let window = UIWindow(windowScene: scene)
      let root = UIViewController()
      window.rootViewController = root
      window.makeKeyAndVisible()
      let sheet = UIViewController()
      let field = UITextField(frame: CGRect(x: 20, y: 100, width: 200, height: 40))
      field.text = "half written"
      field.inputView = UIView()
      sheet.view.addSubview(field)
      window.layoutIfNeeded()
      lock.windows.attach(root.view)
      await withCheckedContinuation { continuation in
        root.present(sheet, animated: false) { continuation.resume() }
      }
      await waitUntil { field.window === window }
      window.makeKey()
      #expect(field.becomeFirstResponder())
      #expect(lock.windows.window(in: scene) == nil)
      return Screen(
        scene: scene, lock: lock, window: window, sheet: sheet, field: field,
        notifications: notifications, previousKey: previousKey, suite: suite)
    }

    @Test func theCoverShowsWhenTheSceneMustNotBeSeen() {
      func shown(
        enabled: Bool = true, locked: Bool = false, covered: Bool = false, background: Bool = false
      ) -> Bool {
        LockCover.isShown(
          isEnabled: enabled, isLocked: locked, isCovered: covered, isSceneInBackground: background)
      }
      #expect(!shown())
      #expect(shown(locked: true))
      #expect(shown(covered: true))
      #expect(!shown(enabled: false, background: true))
    }

    @Test func theCoverTakesTheKeyboardFromTheAppButNotFromTheCall() {
      #expect(LockCover.takesKey(from: nil))
      #expect(LockCover.takesKey(from: .normal))
      #expect(!LockCover.takesKey(from: .normal + 1))
      #expect(LockCover.level > .normal)
      #expect(LockCover.level < .normal + 1)
    }

    @Test func lockingCoversAnOpenSheetAndUnlockingPutsEverythingBack() async throws {
      let screen = try await unlockedScreenWithASheet()
      defer { screen.tearDown() }

      screen.lock.phaseChanged(to: .background)

      let cover = try #require(screen.lock.windows.window(in: screen.scene))
      #expect(!cover.isHidden)
      #expect(cover.windowLevel > screen.window.windowLevel)
      #expect(cover.bounds == screen.window.bounds)
      #expect(cover.isKeyWindow)
      #expect(screen.window.accessibilityElementsHidden)
      #expect(!screen.field.isFirstResponder)
      #expect(screen.field.text == "half written")
      #expect(screen.window.rootViewController?.presentedViewController === screen.sheet)

      await screen.lock.unlock()
      #expect(screen.lock.windows.window(in: screen.scene) === cover)
      screen.lock.phaseChanged(to: .active)

      #expect(screen.lock.windows.window(in: screen.scene) == nil)
      #expect(cover.isHidden)
      #expect(screen.window.isKeyWindow)
      #expect(!screen.window.accessibilityElementsHidden)
      #expect(screen.field.isFirstResponder)
      #expect(screen.field.text == "half written")
      #expect(screen.window.rootViewController?.presentedViewController === screen.sheet)
    }

    @Test func unlockingReturnsToTheFieldWhenAnotherWindowTookTheKeyMeanwhile() async throws {
      let screen = try await unlockedScreenWithASheet()
      defer { screen.tearDown() }
      screen.lock.phaseChanged(to: .inactive)
      let cover = try #require(screen.lock.windows.window(in: screen.scene))
      let other = UIWindow(windowScene: screen.scene)
      other.rootViewController = UIViewController()
      other.makeKeyAndVisible()
      defer { other.isHidden = true }
      await waitUntil { cover.isKeyWindow }

      screen.lock.phaseChanged(to: .active)

      #expect(screen.window.isKeyWindow)
      #expect(screen.field.isFirstResponder)
    }

    @Test func theAppSwitcherCoverAlsoTakesTheKeyboard() async throws {
      let screen = try await unlockedScreenWithASheet()
      defer { screen.tearDown() }

      screen.lock.phaseChanged(to: .inactive)

      let cover = try #require(screen.lock.windows.window(in: screen.scene))
      #expect(cover.isKeyWindow)
      #expect(!screen.field.isFirstResponder)

      screen.lock.phaseChanged(to: .active)

      #expect(screen.lock.windows.window(in: screen.scene) == nil)
      #expect(screen.field.isFirstResponder)
    }

    @Test func whileLockedAFieldThatAsksForTheKeyboardDoesNotKeepIt() async throws {
      let screen = try await unlockedScreenWithASheet()
      defer { screen.tearDown() }
      screen.lock.phaseChanged(to: .background)
      let cover = try #require(screen.lock.windows.window(in: screen.scene))

      #expect(screen.field.becomeFirstResponder())

      await waitUntil { !screen.field.isFirstResponder && cover.isKeyWindow }
    }

    @Test func aSheetPresentedWhileLockedKeepsTheKeyboardFromTheFieldUnderIt() async throws {
      let screen = try await unlockedScreenWithASheet()
      defer { screen.tearDown() }
      screen.lock.phaseChanged(to: .inactive)
      await withCheckedContinuation { continuation in
        screen.sheet.present(UIViewController(), animated: false) { continuation.resume() }
      }

      screen.lock.phaseChanged(to: .active)

      #expect(screen.lock.windows.window(in: screen.scene) == nil)
      #expect(screen.window.isKeyWindow)
      #expect(!screen.field.isFirstResponder)
    }

    @Test func aSceneThatDisconnectsLosesItsLockWindow() async throws {
      let screen = try await unlockedScreenWithASheet()
      defer { screen.tearDown() }
      screen.lock.phaseChanged(to: .background)
      let cover = try #require(screen.lock.windows.window(in: screen.scene))

      screen.notifications.post(name: UIScene.didDisconnectNotification, object: screen.scene)

      #expect(screen.lock.windows.window(in: screen.scene) == nil)
      #expect(cover.isHidden)
      #expect(cover.rootViewController == nil)
      #expect(!screen.window.accessibilityElementsHidden)
    }

    @Test func theAppsRootViewGetsALockWindow() async throws {
      let scene = try #require(
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let suite = "LockWindowTests-\(UUID().uuidString)"
      let defaults = try #require(UserDefaults(suiteName: suite))
      defaults.set(true, forKey: AppLock.enabledKey)
      let lock = AppLock(
        check: FakeCheck(), defaults: defaults, notifications: NotificationCenter())
      let folder = FileManager.default.temporaryDirectory.appending(
        path: suite, directoryHint: .isDirectory)
      let inbox = SharedInbox(root: folder.appending(path: "Inbox", directoryHint: .isDirectory))
      let accounts = AccountsCoordinator(
        registry: AccountRegistry(containerURL: folder), legacyUserId: nil, inbox: inbox,
        callCenter: CallCenter(),
        callSystem: CallKitReporter(provider: FakeCallProvider(), clock: TestClock()),
        temporaryFiles: TemporaryFiles(root: folder.appending(path: "Temporary")),
        storedWebData: { [] }, removeWebData: { _ in }, messageTexts: MessageTextCache(),
        makeRoot: { _, _ in
          RootCoordinator(
            repository: FakeAuthenticationRepository(), appLock: lock,
            signInConfiguration: SignInConfiguration(
              registrationURL: nil, workplaceHomeserver: nil, defaultHomeserver: nil,
              privacyURL: URL(string: "https://twake.app/policy")!),
            webAuthenticator: ClosedWebAuthenticator(), shares: ShareCenter(inbox: inbox))
        })
      let previousKey = scene.keyWindow
      let window = UIWindow(windowScene: scene)
      defer {
        lock.windows.detach()
        window.isHidden = true
        previousKey?.makeKey()
        UserDefaults().removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
      }

      window.rootViewController = UIHostingController(rootView: AccountsView(accounts: accounts))
      window.isHidden = false
      window.layoutIfNeeded()

      await waitUntil { lock.windows.window(in: scene) != nil }
    }

    @Test func aCallWindowAboveKeepsTheKeyboardAndStaysReadable() async throws {
      let screen = try await unlockedScreenWithASheet()
      defer { screen.tearDown() }
      let call = UIWindow(windowScene: screen.scene)
      call.windowLevel = .normal + 1
      call.rootViewController = UIViewController()
      call.makeKeyAndVisible()
      defer { call.isHidden = true }

      screen.lock.phaseChanged(to: .background)

      let cover = try #require(screen.lock.windows.window(in: screen.scene))
      #expect(cover.windowLevel < call.windowLevel)
      #expect(call.isKeyWindow)
      #expect(!call.accessibilityElementsHidden)
      #expect(screen.window.accessibilityElementsHidden)
    }
  }
}
