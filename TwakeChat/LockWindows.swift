import SwiftUI
import UIKit

enum LockCover {
  static let level = UIWindow.Level.normal + 0.5

  static func isShown(
    isEnabled: Bool, isLocked: Bool, isCovered: Bool, isSceneInBackground: Bool
  ) -> Bool {
    isLocked || isCovered || (isEnabled && isSceneInBackground)
  }

  static func takesKey(from keyWindowLevel: UIWindow.Level?) -> Bool {
    guard let keyWindowLevel else { return true }
    return keyWindowLevel < level
  }
}

@MainActor
final class LockWindows: NSObject {
  private final class SceneCover {
    weak var scene: UIWindowScene?
    var window: UIWindow?
    weak var keyWindow: UIWindow?
    weak var responder: UIView?
    weak var frontmost: UIViewController?
    var silenced: [(window: Weak<UIWindow>, wasHidden: Bool)] = []

    init(scene: UIWindowScene) {
      self.scene = scene
    }
  }

  private struct Weak<Value: AnyObject> {
    weak var value: Value?
  }

  private weak var lock: AppLock?
  private var covers: [SceneCover] = []

  init(lock: AppLock, notifications: NotificationCenter) {
    self.lock = lock
    super.init()
    let center = NotificationCenter.default
    for name in [
      UIScene.didEnterBackgroundNotification, UIScene.didActivateNotification,
    ] {
      center.addObserver(self, selector: #selector(refresh), name: name, object: nil)
    }
    center.addObserver(
      self, selector: #selector(refreshSoon), name: UIWindow.didBecomeKeyNotification, object: nil)
    notifications.addObserver(
      self, selector: #selector(sceneDisconnected(_:)),
      name: UIScene.didDisconnectNotification, object: nil)
  }

  func attach(_ anchor: UIView) {
    guard let scene = anchor.window?.windowScene else { return }
    if !covers.contains(where: { $0.scene === scene }) {
      covers.append(SceneCover(scene: scene))
    }
    refresh()
  }

  func window(in scene: UIWindowScene) -> UIWindow? {
    covers.first { $0.scene === scene }?.window
  }

  func detach() {
    for cover in covers { hide(cover) }
    covers.removeAll()
  }

  @objc func refresh() {
    guard let lock else { return }
    for cover in covers {
      guard let scene = cover.scene else { continue }
      let isShown = LockCover.isShown(
        isEnabled: lock.isEnabled, isLocked: lock.isLocked, isCovered: lock.isCovered,
        isSceneInBackground: scene.activationState == .background)
      if isShown {
        show(cover, in: scene, lock: lock)
      } else {
        hide(cover)
      }
    }
  }

  @objc private func refreshSoon() {
    Task { self.refresh() }
  }

  @objc private func sceneDisconnected(_ notification: Notification) {
    let scene = notification.object as? UIScene
    for cover in covers where cover.scene === scene { hide(cover) }
    covers.removeAll { $0.scene == nil || $0.scene === scene }
  }

  private func show(_ cover: SceneCover, in scene: UIWindowScene, lock: AppLock) {
    let isNew = cover.window == nil
    let window = cover.window ?? makeWindow(in: scene, lock: lock)
    cover.window = window
    for app in scene.windows where app !== window && app.windowLevel < LockCover.level {
      if !cover.silenced.contains(where: { $0.window.value === app }) {
        cover.silenced.append((Weak(value: app), app.accessibilityElementsHidden))
      }
      app.accessibilityElementsHidden = true
      if let responder = app.firstResponderInside {
        if isNew {
          cover.responder = responder
          cover.frontmost = app.frontmostController
        }
        app.endEditing(true)
      }
    }
    if scene.keyWindow !== window, LockCover.takesKey(from: scene.keyWindow?.windowLevel) {
      cover.keyWindow = scene.keyWindow ?? cover.keyWindow
      window.makeKey()
    }
    if isNew { UIAccessibility.post(notification: .screenChanged, argument: nil) }
  }

  private func makeWindow(in scene: UIWindowScene, lock: AppLock) -> UIWindow {
    let window = UIWindow(windowScene: scene)
    window.windowLevel = LockCover.level
    window.rootViewController = UIHostingController(rootView: AppLockScreen(lock: lock))
    window.isHidden = false
    window.layoutIfNeeded()
    return window
  }

  private func hide(_ cover: SceneCover) {
    guard let window = cover.window else { return }
    for silenced in cover.silenced {
      silenced.window.value?.accessibilityElementsHidden = silenced.wasHidden
    }
    cover.silenced = []
    let keyWindow = cover.scene?.keyWindow
    let mayTakeKey = keyWindow === window || LockCover.takesKey(from: keyWindow?.windowLevel)
    let shownApp = cover.scene?.windows.first { !$0.isHidden && $0.windowLevel < LockCover.level }
    window.isHidden = true
    window.rootViewController = nil
    cover.window = nil
    if mayTakeKey, let previous = cover.responder?.window ?? cover.keyWindow ?? shownApp {
      previous.makeKey()
      if previous.frontmostController === cover.frontmost {
        cover.responder?.becomeFirstResponder()
      }
    }
    cover.keyWindow = nil
    cover.responder = nil
    UIAccessibility.post(notification: .screenChanged, argument: nil)
  }
}

extension UIWindow {
  fileprivate var frontmostController: UIViewController? {
    var controller = rootViewController
    while let presented = controller?.presentedViewController { controller = presented }
    return controller
  }
}

extension UIView {
  fileprivate var firstResponderInside: UIView? {
    if isFirstResponder { return self }
    return subviews.lazy.compactMap(\.firstResponderInside).first
  }
}

private struct LockWindowAnchor: UIViewRepresentable {
  let lock: AppLock?

  func makeUIView(context: Context) -> AnchorView {
    let view = AnchorView()
    view.lock = lock
    view.isUserInteractionEnabled = false
    view.isAccessibilityElement = false
    return view
  }

  func updateUIView(_ view: AnchorView, context: Context) {}

  final class AnchorView: UIView {
    var lock: AppLock?

    override func didMoveToWindow() {
      super.didMoveToWindow()
      lock?.windows.attach(self)
    }
  }
}

extension View {
  func lockWindow(_ lock: AppLock?) -> some View {
    background(LockWindowAnchor(lock: lock))
  }
}
