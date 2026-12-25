import AVFoundation
import AVKit
import DesignSystem
import Domain
import SwiftUI
import WebKit

struct RoomCallButton: View {
  let calls: RoomCallViewModel
  let title: String

  let isDirect: Bool

  var body: some View {
    if calls.isOpening {
      ProgressView()
    } else {
      ForEach(calls.headerButtons(isDirect: isDirect), id: \.self) { button($0) }
    }
  }

  @ViewBuilder
  private func button(_ kind: CallHeaderButton) -> some View {
    if kind == .voice {
      Button(localized("Voice call"), systemImage: "phone") {
        Task { await calls.open(title: title, isVoice: true) }
      }
      .accessibilityIdentifier(A11yIdentifiers.room.voiceCallButton)
    } else {
      Button(calls.actionTitle, systemImage: kind == .join ? "video.fill" : "video") {
        Task { await calls.open(title: title) }
      }
      .tint(kind == .join ? .green : nil)
      .accessibilityIdentifier(A11yIdentifiers.room.callButton)
    }
  }
}

struct ActiveCallBanner: View {
  let calls: RoomCallViewModel
  let title: String
  let picture: @Sendable (MediaReference) async -> Data?

  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    layout {
      HStack(spacing: 12) {
        Image(systemName: "video.fill")
          .foregroundStyle(.white)
          .frame(width: 32, height: 32)
          .background(Circle().fill(.green))
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          Text(localized("Call in progress"))
            .textStyle(TextStyles.titleSmall)
            .foregroundStyle(SysColors.onSurface)
          if calls.faces.isEmpty {
            Text(participants)
              .textStyle(TextStyles.bodySmall)
              .foregroundStyle(SysColors.textSecondary)
          } else {
            CallFaces(faces: calls.faces, hidden: calls.hiddenCount, picture: picture)
          }
        }
      }
      if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
      Button(calls.bannerAction) {
        Task { await calls.open(title: title) }
      }
      .buttonStyle(.borderedProminent)
      .tint(.green)
      .controlSize(.small)
      .disabled(calls.isOpening)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 16)
    .padding(.vertical, 8)
    .background(.bar)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(calls.bannerLabel)
  }

  private var layout: AnyLayout {
    typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
      : AnyLayout(HStackLayout(spacing: 12))
  }

  private var participants: String {
    switch calls.participantCount {
    case 0: localized("Starting")
    default: localized("\(calls.participantCount) people")
    }
  }
}

private struct CallFaces: View {
  let faces: [CallParticipant]
  let hidden: Int
  let picture: @Sendable (MediaReference) async -> Data?

  var body: some View {
    HStack(spacing: 4) {
      HStack(spacing: -6) {
        ForEach(faces) { face in
          TwakeAvatar(
            name: face.name, size: 24, pictureID: face.avatar?.source,
            load: face.avatar.map { reference in
              { @Sendable [picture] in await picture(reference) }
            })
        }
      }
      if hidden > 0 {
        Text(verbatim: "+\(hidden.formatted())")
          .textStyle(TextStyles.bodySmall)
          .foregroundStyle(SysColors.textSecondary)
      }
    }
  }
}

struct CallOverlay: View {
  let center: CallCenter
  let model: CallWindowModel

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @GestureState private var drag = CGSize.zero

  private struct Placement: Equatable {
    let minimized: Bool
    let corner: CallWindowCorner
    let geometry: CallWindowGeometry
    let isDragging: Bool
  }

  var body: some View {
    if let call = center.call {
      let minimized = center.isMinimized
      let frame = model.geometry.frame(at: model.corner)
      page(of: call)
        .id(call.id)
        .background(Color.black)
        .accessibilityHidden(minimized)
        .frame(
          width: minimized ? frame.width : nil,
          height: minimized ? frame.height : nil
        )
        .clipShape(RoundedRectangle(cornerRadius: minimized ? 12 : 0))
        .overlay {
          if minimized { miniWindow(of: call, frame: frame) }
        }
        .overlay(alignment: .bottomTrailing) {
          if minimized, center.showsMutedMicrophone {
            UnmuteButton(showsTitle: false) { center.unmuteMicrophone() }
              .padding(4)
          }
        }
        .overlay {
          if call.isDeclined { DeclinedNotice() }
        }
        .overlay(alignment: .top) {
          if !minimized { controls }
        }
        .shadow(radius: minimized ? 8 : 0)
        .offset(
          x: minimized ? frame.minX + drag.width : 0,
          y: minimized ? frame.minY + drag.height : 0
        )
        .frame(
          maxWidth: .infinity, maxHeight: .infinity,
          alignment: minimized ? .topLeading : .center
        )
        .ignoresSafeArea()
        .animation(
          reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.85),
          value: Placement(
            minimized: minimized, corner: model.corner, geometry: model.geometry,
            isDragging: drag != .zero)
        )
        .accessibilityAddTraits(minimized ? [] : .isModal)
        .task(id: call.id) { await call.watchPeople() }
        .onChange(of: center.showsMutedMicrophone, initial: true) {
          if center.takeMuteAnnouncement() {
            AccessibilityNotification.Announcement(localized("Microphone muted")).post()
          }
        }
    }
  }

  private func miniWindow(of call: ActiveCall, frame: CGRect) -> some View {
    Color.clear
      .contentShape(Rectangle())
      .onTapGesture { center.restore() }
      .gesture(
        DragGesture(coordinateSpace: .global)
          .updating($drag) { value, drag, _ in drag = value.translation }
          .onEnded { value in
            model.corner = model.geometry.corner(
              nearest: CGPoint(
                x: frame.midX + value.predictedEndTranslation.width,
                y: frame.midY + value.predictedEndTranslation.height))
          }
      )
      .accessibilityElement()
      .accessibilityLabel(localized("Return to call"))
      .accessibilityValue(
        call.participantCount > 0 ? localized("\(call.participantCount) people") : ""
      )
      .accessibilityAddTraits(.isButton)
      .accessibilityAction { center.restore() }
      .accessibilityAction(named: Text(localized("Leave call"))) {
        Task { await center.end() }
      }
  }

  @ViewBuilder
  private func page(of call: ActiveCall) -> some View {
    if let base = call.meetBase {
      MeetPageView(call: call, base: base, center: center, isMinimized: center.isMinimized)
    } else {
      ElementCallWebView(call: call) { message in
        let callId = call.id
        Task { await center.fromWidget(message, callId: callId) }
      }
    }
  }

  private var controls: some View {
    HStack {
      Button {
        center.minimize()
      } label: {
        CallControlGlyph(name: "chevron.down")
          .frame(width: 44, height: 44)
      }
      .accessibilityLabel(localized("Minimize call"))
      Spacer()
      if center.showsMutedMicrophone {
        UnmuteButton(showsTitle: true) { center.unmuteMicrophone() }
        Spacer()
      }
      CallRoutePicker()
        .frame(width: 44, height: 44)
      Button {
        Task { await center.end() }
      } label: {
        CallControlGlyph(name: "phone.down.fill")
          .frame(width: 44, height: 44)
          .background(Circle().fill(.red))
      }
      .accessibilityLabel(localized("Leave call"))
    }
    .padding(.horizontal, 8)
    .safeAreaPadding(.top)
  }
}

private struct UnmuteButton: View {
  let showsTitle: Bool
  let unmute: () -> Void

  var body: some View {
    Button(action: unmute) {
      HStack(spacing: 6) {
        Image(systemName: "mic.slash.fill")
        if showsTitle {
          Text(localized("Unmute"))
            .lineLimit(1)
            .minimumScaleFactor(0.6)
        }
      }
      .font(.body.weight(.semibold))
      .foregroundStyle(.white)
      .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
      .padding(.horizontal, showsTitle ? 14 : 0)
      .frame(minWidth: 44, minHeight: 44)
      .background(Capsule().fill(.black.opacity(0.75)))
      .overlay(Capsule().strokeBorder(.white.opacity(0.6)))
    }
    .accessibilityLabel(localized("Unmute"))
    .accessibilityValue(localized("Microphone muted"))
  }
}

private struct DeclinedNotice: View {
  var body: some View {
    ZStack {
      Color.black
      Text(localized("Declined"))
        .font(.title2.weight(.semibold))
        .foregroundStyle(.white)
    }
    .onAppear { AccessibilityNotification.Announcement(localized("Declined")).post() }
  }
}

struct CallControlGlyph: View {
  let name: String

  var body: some View {
    Image(systemName: name)
      .font(.body.weight(.semibold))
      .foregroundStyle(.white)
      .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
  }
}

private struct CallRoutePicker: UIViewRepresentable {
  func makeUIView(context: Context) -> AVRoutePickerView {
    let picker = AVRoutePickerView()
    picker.tintColor = .white
    picker.activeTintColor = .white
    picker.accessibilityLabel = localized("Audio route")
    return picker
  }

  func updateUIView(_ picker: AVRoutePickerView, context: Context) {}
}

extension WKWebView {
  func releaseCallMedia() {
    navigationDelegate = nil
    uiDelegate = nil
    stopLoading()
    setMicrophoneCaptureState(.none)
    setCameraCaptureState(.none)
    if let blank = URL(string: "about:blank") { load(URLRequest(url: blank)) }
  }
}

struct ElementCallWebView: UIViewRepresentable {
  static let handlerName = "twakeCall"
  static let bridgeScript = """
    window.addEventListener('message', function (event) {
      var data = event.data;
      if (!data || typeof data !== 'object') { return; }
      var fromWidget = data.api === 'fromWidget' && !data.response;
      var answerToWidget = data.api === 'toWidget' && data.response;
      if (fromWidget || answerToWidget) {
        window.webkit.messageHandlers.twakeCall.postMessage(JSON.stringify(data));
      }
    }, false);
    """

  let call: ActiveCall
  let onMessage: @MainActor (String) -> Void

  func makeCoordinator() -> Coordinator { Coordinator(call: call, onMessage: onMessage) }

  func makeUIView(context: Context) -> WKWebView {
    let configuration = WKWebViewConfiguration()
    configuration.allowsInlineMediaPlayback = true
    configuration.allowsPictureInPictureMediaPlayback = true
    configuration.mediaTypesRequiringUserActionForPlayback = []
    let content = WKUserContentController()
    content.addUserScript(
      WKUserScript(
        source: Self.bridgeScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    content.add(WeakMessageHandler(target: context.coordinator), name: Self.handlerName)
    configuration.userContentController = content
    let webView = WKWebView(frame: .zero, configuration: configuration)
    webView.isOpaque = false
    webView.backgroundColor = .black
    webView.uiDelegate = context.coordinator
    context.coordinator.attach(webView)
    webView.load(URLRequest(url: call.url))
    return webView
  }

  func updateUIView(_ webView: WKWebView, context: Context) {}

  static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
    webView.configuration.userContentController.removeScriptMessageHandler(forName: handlerName)
    coordinator.stop()
  }

  @MainActor
  final class Coordinator: NSObject, WKUIDelegate {
    private let call: ActiveCall
    private let onMessage: @MainActor (String) -> Void
    private weak var webView: WKWebView?
    private var forwarding: Task<Void, Never>?

    init(call: ActiveCall, onMessage: @escaping @MainActor (String) -> Void) {
      self.call = call
      self.onMessage = onMessage
    }

    func attach(_ webView: WKWebView) {
      self.webView = webView
      let session = call.session
      call.deliverToWidget = { [weak self] message in
        self?.send(message)
      }
      call.releaseMedia = { [weak webView] in webView?.releaseCallMedia() }
      forwarding = Task { [weak self] in
        for await message in await session.messagesToWidget() {
          self?.send(message)
        }
      }
    }

    func stop() {
      call.deliverToWidget = nil
      call.releaseMedia = nil
      webView?.releaseCallMedia()
      forwarding?.cancel()
      forwarding = nil
    }

    func received(_ body: Any) {
      guard let text = body as? String else { return }
      onMessage(text)
    }

    private func send(_ message: String) {
      webView?.evaluateJavaScript("window.postMessage(\(message), '*')")
    }

    func webView(
      _ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
      initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType
    ) async -> WKPermissionDecision {
      origin.host == call.url.host() ? .grant : .deny
    }
  }
}

@MainActor
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
  private weak var target: ElementCallWebView.Coordinator?

  init(target: ElementCallWebView.Coordinator) {
    self.target = target
  }

  func userContentController(
    _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    target?.received(message.body)
  }
}

extension CallTextSize {
  init(_ size: DynamicTypeSize) {
    self =
      switch size {
      case .xSmall: .xSmall
      case .small: .small
      case .medium: .medium
      case .large: .large
      case .xLarge: .xLarge
      case .xxLarge: .xxLarge
      case .xxxLarge: .xxxLarge
      case .accessibility1: .accessibility1
      case .accessibility2: .accessibility2
      case .accessibility3: .accessibility3
      case .accessibility4: .accessibility4
      case .accessibility5: .accessibility5
      @unknown default: .large
      }
  }
}

struct RoomCallPresentation: ViewModifier {
  let calls: RoomCallViewModel?
  let roomId: String
  let title: String

  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.dynamicTypeSize) private var typeSize

  func body(content: Content) -> some View {
    content
      .onChange(of: colorScheme, initial: true) { _, scheme in
        calls?.colorScheme = scheme == .light ? .light : .dark
      }
      .onChange(of: typeSize, initial: true) { _, size in
        calls?.textSize = CallTextSize(size)
      }
      .task(id: roomId) {
        guard let calls else { return }
        await calls.load()
        await calls.watch()
      }
      .task(id: roomId) {
        await calls?.joinWhenAvailable(title: title)
      }
      .onChange(of: calls?.center.pendingJoinRoomId) { _, pending in
        guard pending == roomId else { return }
        Task { await calls?.joinWhenAvailable(title: title) }
      }
      .alert(
        calls?.errorMessage ?? "",
        isPresented: Binding(
          get: { calls?.errorMessage != nil }, set: { if !$0 { calls?.errorMessage = nil } })
      ) {
        Button(localized("OK"), role: .cancel) {}
      }
      .confirmationDialog(
        calls?.replaceCallPrompt ?? "",
        isPresented: Binding(
          get: { calls?.replaceCallPrompt != nil },
          set: { if !$0 { calls?.cancelReplace() } }),
        titleVisibility: .visible
      ) {
        Button(localized("End call"), role: .destructive) {
          guard let calls, let pending = calls.takeReplace() else { return }
          Task { await calls.completeReplace(pending) }
        }
        .accessibilityIdentifier(A11yIdentifiers.room.confirmEndCall)
        Button(localized("Cancel"), role: .cancel) {
          calls?.cancelReplace()
        }
      } message: {
        Text(localized("You are already in a call. End it to join this one?"))
      }
  }

}

extension View {
  func roomCalls(_ calls: RoomCallViewModel?, roomId: String, title: String) -> some View {
    modifier(RoomCallPresentation(calls: calls, roomId: roomId, title: title))
  }
}
