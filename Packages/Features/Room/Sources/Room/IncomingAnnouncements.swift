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

private final class AnnouncementGate {
  var isActive = false
  var isLocked = false
}

private struct IncomingAnnouncementObserver: View {
  let viewModel: RoomViewModel
  let callCenter: CallCenter
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.isAppLocked) private var isLocked
  @State private var gate = AnnouncementGate()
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
    Color.clear
      .accessibilityHidden(true)
      .onAppear {
        gate.isActive = scenePhase == ScenePhase.active
        gate.isLocked = isLocked
        announcer = makeAnnouncer()
        observe(feed)
      }
      .onDisappear {
        announcer?.stop()
        announcer = nil
      }
      .onChange(of: feed) { _, feed in observe(feed) }
      .onChange(of: viewModel.draft) { announcer?.userTyped() }
      .onChange(of: scenePhase) { _, phase in gate.isActive = phase == ScenePhase.active }
      .onChange(of: isLocked) { _, isLocked in gate.isLocked = isLocked }
  }

  private func observe(_ feed: Feed) {
    guard let items = feed.items else { return }
    announcer?.observe(items, isLive: feed.isLive)
  }

  private func makeAnnouncer() -> IncomingAnnouncer {
    let gate = gate
    let callCenter = callCenter
    return IncomingAnnouncer(
      canSpeak: {
        gate.isActive && !gate.isLocked && callCenter.call == nil && !callCenter.audio.isInCall
          && !callCenter.audio.isRecording && !callCenter.voicePlayer.isPlaying
      },
      speak: { AccessibilityNotification.Announcement($0.spoken).post() })
  }
}
