import Observation
import SwiftUI
import UIKit

@MainActor @Observable
final class CallWindowModel {
  var geometry = CallWindowGeometry()
  var corner = CallWindowCorner.bottomTrailing
}

@MainActor
final class CallWindowHost: NSObject {
  let model = CallWindowModel()
  private(set) var window: CallWindow?
  private weak var center: CallCenter?
  private var anchors: [WeakAnchor] = []
  private var keyboard = CGRect.zero
  private var isTracking = false
  private var wasMinimized: Bool?

  private struct WeakAnchor {
    weak var view: UIView?
  }

  override init() {
    super.init()
    NotificationCenter.default.addObserver(
      self, selector: #selector(keyboardWillChange(_:)),
      name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(sceneDisconnected(_:)),
      name: UIScene.didDisconnectNotification, object: nil)
  }

  func attach(_ anchor: UIView, center: CallCenter) {
    self.center = center
    anchors.removeAll { $0.view == nil || $0.view === anchor }
    anchors.append(WeakAnchor(view: anchor))
    if isTracking {
      update()
    } else {
      isTracking = true
      track()
    }
  }

  func layout() {
    guard let window else { return }
    let insets = window.safeAreaInsets
    let keyboardInWindow = window.convert(keyboard, from: window.screen.coordinateSpace)
    let geometry = CallWindowGeometry(
      bounds: window.bounds.size,
      safeArea: .init(
        top: insets.top, leading: insets.left, bottom: insets.bottom, trailing: insets.right),
      keyboardOverlap: keyboard.isEmpty
        ? 0
        : CallWindowGeometry.keyboardOverlap(of: keyboardInWindow, in: window.bounds.size))
    if model.geometry != geometry { model.geometry = geometry }
  }

  private var mainWindow: UIWindow? {
    let scene = window?.windowScene
    return anchors.lazy.compactMap { $0.view?.window }.first { $0.windowScene === scene }
  }

  private var preferredScene: UIWindowScene? {
    let scenes = anchors.compactMap { $0.view?.window?.windowScene }
    return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
  }

  private func track() {
    guard let center else {
      isTracking = false
      return dismiss()
    }
    withObservationTracking {
      _ = center.call?.id
      _ = center.isMinimized
    } onChange: { [weak self] in
      Task { @MainActor in self?.track() }
    }
    update()
  }

  private func update() {
    guard let center, center.call != nil else { return dismiss() }
    if window == nil {
      guard let scene = preferredScene else { return }
      present(center, in: scene)
    }
    focus(minimized: center.isMinimized)
  }

  private func present(_ center: CallCenter, in scene: UIWindowScene) {
    let window = CallWindow(windowScene: scene)
    window.windowLevel = .normal + 1
    window.backgroundColor = .clear
    window.callCenter = center
    window.host = self
    let controller = CallWindowController(rootView: CallOverlay(center: center, model: model))
    controller.view.backgroundColor = .clear
    controller.host = self
    window.rootViewController = controller
    self.window = window
    window.isHidden = false
    layout()
  }

  private func focus(minimized: Bool) {
    guard let window, wasMinimized != minimized else { return }
    wasMinimized = minimized
    window.accessibilityViewIsModal = !minimized
    if minimized {
      giveBackKey(from: window)
    } else {
      mainWindow?.endEditing(true)
      window.makeKey()
    }
    window.rootViewController?.setNeedsStatusBarAppearanceUpdate()
    UIAccessibility.post(notification: .screenChanged, argument: nil)
  }

  private func giveBackKey(from window: UIWindow) {
    guard window.isKeyWindow else { return }
    window.endEditing(true)
    mainWindow?.makeKey()
  }

  private func dismiss() {
    guard let window else { return }
    window.rootViewController?.view.layoutIfNeeded()
    giveBackKey(from: window)
    window.isHidden = true
    window.rootViewController = nil
    self.window = nil
    wasMinimized = nil
    UIAccessibility.post(notification: .screenChanged, argument: nil)
  }

  @objc private func keyboardWillChange(_ notification: Notification) {
    keyboard = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect ?? .zero
    layout()
  }

  @objc private func sceneDisconnected(_ notification: Notification) {
    guard let window, let scene = window.windowScene, notification.object as? UIScene === scene
    else { return }
    anchors.removeAll { $0.view?.window?.windowScene === scene || $0.view == nil }
    guard let next = preferredScene else { return dismiss() }
    window.windowScene = next
    layout()
  }

  var underneath: UIViewController? {
    var controller = mainWindow?.rootViewController
    while let presented = controller?.presentedViewController { controller = presented }
    return controller
  }

  var isMinimized: Bool { center?.isMinimized ?? false }
}

final class CallWindow: UIWindow {
  weak var callCenter: CallCenter?
  weak var host: CallWindowHost?

  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    guard let callCenter, let host, callCenter.isMinimized,
      rootViewController?.presentedViewController == nil
    else { return super.point(inside: point, with: event) }
    return host.model.geometry.frame(at: host.model.corner).contains(point)
  }
}

final class CallWindowController: UIHostingController<CallOverlay> {
  weak var host: CallWindowHost?

  override var preferredStatusBarStyle: UIStatusBarStyle {
    guard let host, host.isMinimized else { return .lightContent }
    return host.underneath?.preferredStatusBarStyle ?? .default
  }

  override var prefersStatusBarHidden: Bool {
    guard let host, host.isMinimized else { return false }
    return host.underneath?.prefersStatusBarHidden ?? false
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    host?.layout()
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    host?.layout()
  }
}

private struct CallWindowAnchor: UIViewRepresentable {
  let center: CallCenter

  func makeUIView(context: Context) -> AnchorView {
    let view = AnchorView()
    view.callCenter = center
    view.isUserInteractionEnabled = false
    view.isAccessibilityElement = false
    return view
  }

  func updateUIView(_ view: AnchorView, context: Context) {}

  final class AnchorView: UIView {
    weak var callCenter: CallCenter?

    override func didMoveToWindow() {
      super.didMoveToWindow()
      guard window != nil, let callCenter else { return }
      callCenter.windowHost.attach(self, center: callCenter)
    }
  }
}

extension View {
  public func callWindow(_ center: CallCenter) -> some View {
    background(CallWindowAnchor(center: center))
  }
}
