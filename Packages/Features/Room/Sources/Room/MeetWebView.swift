import CryptoKit
import DesignSystem
import Domain
import Observation
import SwiftUI
import WebKit

final class MeetCallSession: CallWidgetSession {
  let url: URL
  let userId: String
  let widgetId: String? = nil

  init(url: URL, userId: String) {
    self.url = url
    self.userId = userId
  }

  func messagesToWidget() async -> AsyncStream<String> { AsyncStream { $0.finish() } }
  func receiveFromWidget(_ message: String) async {}
  func end() async {}
}

public enum MeetWebData {
  public static func identifier(userId: String) -> UUID {
    let bytes = Array(SHA256.hash(data: Data(userId.utf8)).prefix(16))
    return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
  }

  public static func orphans(_ stored: [UUID], signedInUserIds: [String]) -> [UUID] {
    let kept = Set(signedInUserIds.map { identifier(userId: $0) })
    return stored.filter { !kept.contains($0) }
  }

  @MainActor
  public static func stored() async -> [UUID] {
    _ = WKWebsiteDataStore.default()
    return await WKWebsiteDataStore.allDataStoreIdentifiers
  }

  @MainActor
  public static func remove(_ identifier: UUID) async {
    await WKWebsiteDataStore(forIdentifier: identifier).removeData(
      ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    for _ in 0..<10 {
      guard await WKWebsiteDataStore.allDataStoreIdentifiers.contains(identifier) else { return }
      do {
        try await WKWebsiteDataStore.remove(forIdentifier: identifier)
        return
      } catch {
        try? await Task.sleep(for: .milliseconds(500))
      }
    }
  }
}

@MainActor @Observable
final class MeetPageState {
  enum Event: Equatable {
    case none
    case joined
    case left
  }

  private(set) var hasFailed = false
  private(set) var isAway = false
  private(set) var attempt = 0

  @ObservationIgnored private let room: URL
  @ObservationIgnored private let base: URL
  @ObservationIgnored private var wasInRoom = false

  init(room: URL, base: URL) {
    self.room = room
    self.base = base
  }

  func committed(_ url: URL) {
    isAway = !MeetLink.isSameOrigin(url, base: base)
    if isAway { wasInRoom = false }
  }

  func settled(_ url: URL) -> Event {
    committed(url)
    guard !isAway, !hasFailed else { return .none }
    if MeetLink.isSignIn(url) {
      wasInRoom = false
      return .none
    }
    if !MeetLink.hasLeft(room: room, current: url, base: base) {
      wasInRoom = true
      return .joined
    }
    return wasInRoom ? .left : .none
  }

  func responded(status: Int, url: URL) {
    let isForeignSignIn =
      (status == 401 || status == 403) && !MeetLink.isSameOrigin(url, base: base)
    hasFailed = status >= 400 && !isForeignSignIn
  }

  func failed(_ error: any Error) {
    let error = error as NSError
    let isCancelled =
      error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled
      || error.domain == "WebKitErrorDomain" && error.code == 102
    if !isCancelled { hasFailed = true }
  }

  func retry() {
    hasFailed = false
    isAway = false
    wasInRoom = false
    attempt += 1
  }
}

struct MeetPageView: View {
  let call: ActiveCall
  let base: URL
  let center: CallCenter
  let isMinimized: Bool
  @State private var state: MeetPageState
  @Environment(\.openURL) private var openURL

  init(call: ActiveCall, base: URL, center: CallCenter, isMinimized: Bool) {
    self.call = call
    self.base = base
    self.center = center
    self.isMinimized = isMinimized
    _state = State(initialValue: MeetPageState(room: call.url, base: base))
  }

  var body: some View {
    MeetWebView(call: call, base: base, center: center, state: state, attempt: state.attempt)
      .overlay {
        if state.hasFailed, !isMinimized { failure }
      }
      .overlay(alignment: .bottom) {
        if state.isAway, !state.hasFailed, !isMinimized {
          safariButton
            .buttonStyle(.borderedProminent)
            .padding(.bottom, 8)
            .safeAreaPadding(.bottom)
        }
      }
      .onChange(of: state.hasFailed) { _, hasFailed in
        if hasFailed {
          AccessibilityNotification.Announcement(localized("The call could not be loaded.")).post()
        }
      }
  }

  private var failure: some View {
    VStack(spacing: 16) {
      Text(localized("The call could not be loaded."))
        .textStyle(TextStyles.titleSmall)
        .foregroundStyle(.white)
        .multilineTextAlignment(.center)
      Button(localized("Retry")) { state.retry() }
        .buttonStyle(.borderedProminent)
      safariButton
        .buttonStyle(.bordered)
        .tint(.white)
    }
    .padding(24)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.black)
    .padding(.top, 96)
    .background(Color.black)
  }

  private var safariButton: some View {
    Button(localized("Open in Safari"), systemImage: "safari") {
      openURL(call.url)
      Task { await center.endIfCurrent(call.id) }
    }
  }
}

struct MeetWebView: UIViewRepresentable {
  let call: ActiveCall
  let base: URL
  let center: CallCenter
  let state: MeetPageState
  let attempt: Int
  @Environment(\.openURL) private var openURL

  func makeCoordinator() -> Coordinator {
    Coordinator(call: call, base: base, center: center, state: state) { openURL($0) }
  }

  func makeUIView(context: Context) -> WKWebView {
    let configuration = WKWebViewConfiguration()
    let userId = call.session.userId
    configuration.websiteDataStore =
      userId.isEmpty
      ? .nonPersistent()
      : WKWebsiteDataStore(forIdentifier: MeetWebData.identifier(userId: userId))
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

  func updateUIView(_ webView: WKWebView, context: Context) {
    guard context.coordinator.attempt != attempt else { return }
    context.coordinator.attempt = attempt
    webView.load(URLRequest(url: call.url))
  }

  static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
    coordinator.stop()
    webView.stopLoading()
    webView.setCameraCaptureState(.none)
    webView.setMicrophoneCaptureState(.none)
  }

  @MainActor
  final class Coordinator: NSObject, WKUIDelegate, WKNavigationDelegate {
    var attempt = 0
    private let call: ActiveCall
    private let base: URL
    private let center: CallCenter
    private let state: MeetPageState
    private let openOutside: @MainActor (URL) -> Void
    private var observation: NSKeyValueObservation?
    private var captureObservation: NSKeyValueObservation?
    private weak var webView: WKWebView?

    init(
      call: ActiveCall, base: URL, center: CallCenter, state: MeetPageState,
      openOutside: @escaping @MainActor (URL) -> Void
    ) {
      self.call = call
      self.base = base
      self.center = center
      self.state = state
      self.openOutside = openOutside
    }

    func attach(_ webView: WKWebView) {
      webView.uiDelegate = self
      webView.navigationDelegate = self
      self.webView = webView
      let center = center
      let id = call.id
      captureObservation = webView.observe(\.microphoneCaptureState) {
        [weak call = self.call] webView, _ in
        MainActor.assumeIsolated {
          call?.microphoneCapture = MeetMicrophone.Capture(webView.microphoneCaptureState)
          guard center.call?.id == id, center.microphoneMuted,
            webView.microphoneCaptureState == .active
          else { return }
          webView.setMicrophoneCaptureState(.muted)
        }
      }
      call.releaseMedia = { [weak self] in self?.release() }
      call.deliverToWidget = { [weak webView] message in
        guard let enabled = CallWidgetAction.audioEnabled(message, api: "toWidget") else { return }
        webView?.setMicrophoneCaptureState(enabled ? .active : .muted)
      }
      observation = webView.observe(\.url) { [weak self] webView, _ in
        MainActor.assumeIsolated {
          guard !webView.isLoading else { return }
          self?.settled(webView)
        }
      }
    }

    func stop() {
      call.deliverToWidget = nil
      call.releaseMedia = nil
      release()
    }

    private func release() {
      observation = nil
      captureObservation = nil
      call.microphoneCapture = .none
      webView?.releaseCallMedia()
    }

    private func settled(_ webView: WKWebView) {
      guard let url = webView.url else { return }
      let center = center
      let id = call.id
      switch state.settled(url) {
      case .joined: center.pageLoaded(callId: id)
      case .left: Task { await center.endIfCurrent(id) }
      case .none: break
      }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
      if let url = webView.url { state.committed(url) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
      settled(webView)
    }

    func webView(
      _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
      withError error: any Error
    ) {
      state.failed(error)
    }

    func webView(
      _ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error
    ) {
      state.failed(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
      state.failed(URLError(.networkConnectionLost))
    }

    func webViewDidClose(_ webView: WKWebView) {
      let center = center
      let id = call.id
      Task { await center.endIfCurrent(id) }
    }

    func webView(
      _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse
    ) async -> WKNavigationResponsePolicy {
      if navigationResponse.isForMainFrame,
        let response = navigationResponse.response as? HTTPURLResponse
      {
        state.responded(status: response.statusCode, url: response.url ?? base)
      }
      return .allow
    }

    func webView(
      _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
      guard let url = navigationAction.request.url, let target = navigationAction.targetFrame,
        target.isMainFrame || !MeetLink.isWeb(url)
      else { return .allow }
      let decision = MeetLink.navigation(
        to: url, from: webView.url, base: base,
        isLinkTap: navigationAction.navigationType == .linkActivated, opensNewWindow: false)
      switch decision {
      case .openOutside: openOutside(url)
      case .drop: break
      case .load, .loadInPlace: return .allow
      }
      return .cancel
    }

    func webView(
      _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
      for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
      guard let url = navigationAction.request.url else { return nil }
      switch MeetLink.navigation(
        to: url, from: webView.url, base: base, isLinkTap: true, opensNewWindow: true)
      {
      case .openOutside: openOutside(url)
      case .load, .loadInPlace: webView.load(navigationAction.request)
      case .drop: break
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

extension MeetMicrophone.Capture {
  init(_ state: WKMediaCaptureState) {
    self =
      switch state {
      case .active: .active
      case .muted: .muted
      default: .none
      }
  }
}
