import Domain
import SwiftUI
import WebKit

final class MeetCallSession: CallWidgetSession {
  let url: URL
  let userId = ""

  init(url: URL) {
    self.url = url
  }

  func messagesToWidget() async -> AsyncStream<String> { AsyncStream { $0.finish() } }
  func receiveFromWidget(_ message: String) async {}
  func end() async {}
}

struct MeetWebView: UIViewRepresentable {
  let call: ActiveCall
  let base: URL
  let center: CallCenter
  @Environment(\.openURL) private var openURL

  func makeCoordinator() -> Coordinator {
    Coordinator(call: call, base: base, center: center) { openURL($0) }
  }

  func makeUIView(context: Context) -> WKWebView {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.allowsInlineMediaPlayback = true
    configuration.allowsPictureInPictureMediaPlayback = true
    configuration.mediaTypesRequiringUserActionForPlayback = []
    let webView = WKWebView(frame: .zero, configuration: configuration)
    webView.isOpaque = false
    webView.backgroundColor = .black
    context.coordinator.attach(webView)
    webView.load(URLRequest(url: call.url))
    return webView
  }

  func updateUIView(_ webView: WKWebView, context: Context) {}

  static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
    coordinator.stop()
    webView.setCameraCaptureState(.none)
    webView.setMicrophoneCaptureState(.none)
  }

  @MainActor
  final class Coordinator: NSObject, WKUIDelegate, WKNavigationDelegate {
    private let call: ActiveCall
    private let base: URL
    private let center: CallCenter
    private let openOutside: @MainActor (URL) -> Void
    private var observation: NSKeyValueObservation?
    private var wasInRoom = false

    init(
      call: ActiveCall, base: URL, center: CallCenter,
      openOutside: @escaping @MainActor (URL) -> Void
    ) {
      self.call = call
      self.base = base
      self.center = center
      self.openOutside = openOutside
    }

    func attach(_ webView: WKWebView) {
      webView.uiDelegate = self
      webView.navigationDelegate = self
      call.deliverToWidget = { [weak webView] message in
        guard let enabled = CallWidgetAction.audioEnabled(message, api: "toWidget") else { return }
        webView?.setMicrophoneCaptureState(enabled ? .active : .muted)
      }
      observation = webView.observe(\.url) { [weak self] webView, _ in
        MainActor.assumeIsolated { self?.moved(webView) }
      }
    }

    func stop() {
      call.deliverToWidget = nil
      observation = nil
    }

    private func moved(_ webView: WKWebView) {
      guard wasInRoom, !webView.isLoading, let url = webView.url,
        MeetLink.hasLeft(room: call.url, current: url, base: base)
      else { return }
      leave()
    }

    private func leave() {
      let center = center
      let id = call.id
      Task { await center.endIfCurrent(id) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
      guard let url = webView.url, MeetLink.isSameOrigin(url, base: base),
        !MeetLink.hasLeft(room: call.url, current: url, base: base)
      else { return }
      wasInRoom = true
      center.pageLoaded(callId: call.id)
    }

    func webViewDidClose(_ webView: WKWebView) {
      leave()
    }

    func webView(
      _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
      guard let url = navigationAction.request.url, let target = navigationAction.targetFrame,
        target.isMainFrame
      else { return .allow }
      let decision = MeetLink.navigation(
        to: url, base: base, isLinkTap: navigationAction.navigationType == .linkActivated,
        opensNewWindow: false)
      guard decision == .openOutside else { return .allow }
      openOutside(url)
      return .cancel
    }

    func webView(
      _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
      for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
      guard let url = navigationAction.request.url else { return nil }
      switch MeetLink.navigation(to: url, base: base, isLinkTap: true, opensNewWindow: true) {
      case .openOutside: openOutside(url)
      case .load, .loadInPlace: webView.load(navigationAction.request)
      }
      return nil
    }

    func webView(
      _ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
      initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType
    ) async -> WKPermissionDecision {
      MeetLink.isSameOrigin(
        scheme: origin.protocol, host: origin.host, port: origin.port, base: base)
        ? .grant : .deny
    }
  }
}
