import Domain
import Foundation
import Observation
import SwiftUI
import Testing
import UIKit
import WebKit

@testable import Room
@testable import TwakeChat

@MainActor
@Suite(.serialized)
struct CallWindowTests {
  private final class BlankSession: CallWidgetSession, @unchecked Sendable {
    let url = URL(string: "about:blank")!
    let userId = "@me:example.org"
    let widgetId: String? = nil
    func messagesToWidget() async -> AsyncStream<String> { AsyncStream { $0.finish() } }
    func receiveFromWidget(_ message: String) async {}
    func end() async {}
  }

  @Observable
  final class Prompts {
    var shown = [false, false]
  }

  private struct Screen: View {
    let center: CallCenter
    let prompts: Prompts

    var body: some View {
      Color.clear.minimizesCall(center, when: prompts.shown)
    }
  }

  private func wait(
    _ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation
  ) async {
    for _ in 0..<500 {
      if condition() { return }
      try? await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("The condition never became true", sourceLocation: sourceLocation)
  }

  private func webView(in view: UIView?) -> WKWebView? {
    guard let view else { return nil }
    if let webView = view as? WKWebView { return webView }
    return view.subviews.lazy.compactMap { self.webView(in: $0) }.first
  }

  private func appWindow() throws -> (UIWindow, UIView) {
    let scene = try #require(
      UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.rootViewController = UIViewController()
    window.makeKeyAndVisible()
    let anchor = UIView()
    window.addSubview(anchor)
    return (window, anchor)
  }

  @Test func theCallHasItsOwnWindowAboveTheAppUntilItEnds() async throws {
    let (app, anchor) = try appWindow()
    defer { app.isHidden = true }
    let center = CallCenter()
    center.windowHost.attach(anchor, center: center)
    #expect(center.windowHost.window == nil)

    let call = ActiveCall(session: BlankSession(), title: "Room")
    await center.start(call, roomId: "!r", system: nil)
    await wait { center.windowHost.window != nil }
    let window = try #require(center.windowHost.window)

    #expect(window.windowLevel > app.windowLevel)
    #expect(window.accessibilityViewIsModal)
    #expect(window.isKeyWindow)
    await wait { webView(in: window) != nil }
    let page = webView(in: window)

    center.minimize()
    await wait { !window.accessibilityViewIsModal }
    #expect(!window.isKeyWindow)
    window.layoutIfNeeded()
    let geometry = center.windowHost.model.geometry
    let mini = geometry.frame(at: .bottomTrailing)
    #expect(window.point(inside: CGPoint(x: mini.midX, y: mini.midY), with: nil))
    #expect(!window.point(inside: CGPoint(x: 1, y: mini.midY), with: nil))
    #expect(webView(in: window) === page)

    center.restore()
    await wait { window.accessibilityViewIsModal }
    #expect(window.point(inside: CGPoint(x: 1, y: mini.midY), with: nil))
    #expect(webView(in: window) === page)

    await center.end()
    await wait { center.windowHost.window == nil }
    #expect(window.isHidden)
    #expect(!window.isKeyWindow)
    await wait { call.deliverToWidget == nil }
  }

  @Test func aCallStartedBeforeTheSceneAppearsGetsItsWindowThen() async throws {
    let (app, anchor) = try appWindow()
    defer { app.isHidden = true }
    let center = CallCenter()
    await center.start(
      ActiveCall(session: BlankSession(), title: "Room"), roomId: "!r", system: nil)

    center.windowHost.attach(anchor, center: center)

    #expect(center.windowHost.window != nil)
    await center.end()
    await wait { center.windowHost.window == nil }
  }

  @Test func aPromptThatAppearsDuringTheCallMinimizesIt() async throws {
    let (app, anchor) = try appWindow()
    defer { app.isHidden = true }
    let center = CallCenter()
    let prompts = Prompts()
    app.rootViewController = UIHostingController(
      rootView: Screen(center: center, prompts: prompts))
    app.rootViewController?.view.addSubview(anchor)
    await center.start(
      ActiveCall(session: BlankSession(), title: "Room"), roomId: "!r", system: nil)
    app.layoutIfNeeded()
    try await Task.sleep(for: .milliseconds(50))
    #expect(!center.isMinimized)

    prompts.shown = [true, false]
    await wait { center.isMinimized }

    center.restore()
    prompts.shown = [false, false]
    try await Task.sleep(for: .milliseconds(50))
    #expect(!center.isMinimized)

    prompts.shown = [false, true]
    await wait { center.isMinimized }
    await center.end()
  }

  @Test func theCallCenterIsReleasedAfterItsCall() async throws {
    let (app, anchor) = try appWindow()
    defer { app.isHidden = true }
    var center: CallCenter? = CallCenter()
    weak var released: CallCenter?
    released = center
    if let strong = center { strong.windowHost.attach(anchor, center: strong) }
    await center?.start(
      ActiveCall(session: BlankSession(), title: "Room"), roomId: "!r", system: nil)
    await wait { released?.windowHost.window != nil }
    await center?.end()
    await wait { released?.windowHost.window == nil }

    center = nil

    await wait { released == nil }
  }
}
