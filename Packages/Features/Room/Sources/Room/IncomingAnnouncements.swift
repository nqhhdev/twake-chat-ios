import Domain
import SwiftUI

extension EnvironmentValues {
  @Entry public var isAppLocked = false
}

extension IncomingAnnouncement {
  var spoken: String {
    switch self {
    case .message(let message): "\(message.senderName): \(Self.text(of: message))"
    case .several(let count): localized("\(count) new messages")
    }
  }

  private static func text(of message: TimelineMessage) -> String {
    if let formatted = message.formatted, formatted.hasSpoiler {
      return formatted.runs.map { run in
        run[SpoilerAttribute.self] == true
          ? localized("Spoiler") : String(formatted[run.range].characters)
      }.joined()
    }
    if let text = message.body.plainText, !text.isEmpty { return text }
    return switch message.body {
    case .image: localized("Picture")
    case .video: localized("Video")
    case .audio: localized("Audio")
    case .file: localized("File")
    case .location: localized("Location")
    case .sticker: localized("Sticker")
    case .poll: localized("Poll")
    default: ""
    }
  }
}

struct IncomingAnnouncements: ViewModifier {
  let viewModel: RoomViewModel
  let callCenter: CallCenter
  @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverRunning

  func body(content: Content) -> some View {
    content.background {
      if isVoiceOverRunning {
        IncomingAnnouncementObserver(viewModel: viewModel, callCenter: callCenter)
      }
    }
  }
}

private struct IncomingAnnouncementObserver: View {
  let viewModel: RoomViewModel
  let callCenter: CallCenter
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.isAppLocked) private var isLocked
  @State private var gate: AnnouncementGate?
  @State private var announcer: IncomingAnnouncer?

  private struct Feed: Equatable {
    let items: [TimelineItem]?
    let isLive: Bool
  }

  private var feed: Feed {
    let items: [TimelineItem]? =
      if case .loaded(let items) = viewModel.state { items } else { nil }
    return Feed(items: items, isLive: viewModel.place == nil && !viewModel.isOpeningPlace)
  }

  var body: some View {
    Group {
      if let gate {
        ChatSurfaceProbe(surface: gate.surface)
      } else {
        Color.clear
      }
    }
    .accessibilityHidden(true)
    .allowsHitTesting(false)
    .onAppear { start() }
    .onDisappear { stop() }
    .onChange(of: feed) { _, feed in observe(feed) }
    .onChange(of: viewModel.typedEdits) { announcer?.userTyped() }
    .onChange(of: viewModel.sendCount) { announcer?.messageSent() }
    .onChange(of: scenePhase) { _, phase in gate?.isActive = phase == ScenePhase.active }
    .onChange(of: isLocked) { _, isLocked in gate?.isLocked = isLocked }
  }

  private func start() {
    let viewModel = viewModel
    let gate = AnnouncementGate(
      chat: "\(viewModel.roomId) \(viewModel.threadRootId ?? "")",
      audio: callCenter.audio, voicePlayer: callCenter.voicePlayer,
      isShowingActions: { viewModel.focus != nil })
    gate.isActive = scenePhase == ScenePhase.active
    gate.isLocked = isLocked
    gate.join()
    self.gate = gate
    announcer = IncomingAnnouncer(
      canSpeak: { gate.canSpeak },
      speak: { AccessibilityNotification.Announcement($0.spoken).post() })
    observe(feed)
  }

  private func stop() {
    gate?.leave()
    gate = nil
    announcer?.stop()
    announcer = nil
  }

  private func observe(_ feed: Feed) {
    guard let items = feed.items else { return }
    announcer?.observe(items, isLive: feed.isLive)
  }
}
