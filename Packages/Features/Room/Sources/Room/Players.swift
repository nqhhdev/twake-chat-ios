import AVKit
import DesignSystem
import Domain
import SwiftUI

/// The speeds the audio player's button turns through, in the web client's order.
enum PlaybackSpeed: Float, CaseIterable, Sendable {
  case normal = 1
  case faster = 1.5
  case fastest = 2
  case slower = 0.5

  /// The speed after this one; the last turns back to the first.
  var next: PlaybackSpeed {
    let all = Self.allCases
    let index = all.firstIndex(of: self) ?? 0
    return all[(index + 1) % all.count]
  }

  /// "1×", "1.5×", "2×", "0.5×".
  var label: String { String(format: "%g×", rawValue) }
}

/// The speed every voice and audio message plays at, kept until the app quits so the next message plays at it too.
@MainActor @Observable
final class PlaybackSpeedSetting {
  static let shared = PlaybackSpeedSetting()

  private(set) var speed: PlaybackSpeed = .normal

  func turn() { speed = speed.next }
}

/// A voice message or audio file, played in the bubble as Telegram and iMessage play them: a round play/pause button,
/// bars that fill as it plays and dance while playing, and the time left. The file downloads on the first tap.
struct AudioMessageRow: View {
  let message: TimelineMessage
  let viewModel: RoomViewModel

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var colorScheme
  @Environment(CallCenter.self) private var callCenter
  @State private var player: AVAudioPlayer?
  @State private var audioFile: DownloadedMedia?
  @State private var isLoading = false
  @State private var isPlaying = false
  @State private var holdsAudioSession = false
  @State private var progress: Double = 0
  @State private var duration: TimeInterval = 0
  private let speedSetting = PlaybackSpeedSetting.shared
  private let bars: [CGFloat]

  init(message: TimelineMessage, viewModel: RoomViewModel) {
    self.message = message
    self.viewModel = viewModel
    let seed = message.eventId ?? message.transactionId ?? message.senderId
    bars = VoiceWaveformCache.shared.heights(seed: seed, waveform: message.voice?.waveform ?? [])
      .map {
        CGFloat($0)
      }
  }

  private var length: TimeInterval { duration > 0 ? duration : message.voice?.duration ?? 0 }

  private var waveformWidth: CGFloat {
    guard bars.count > 1 else { return CGFloat(bars.count) * 3 }
    return CGFloat(bars.count) * 3 + CGFloat(bars.count - 1) * 2
  }

  var body: some View {
    HStack(spacing: 10) {
      Button(action: toggle) {
        ZStack {
          Circle().fill(SysColors.primary).frame(width: 40, height: 40)
          if isLoading {
            ProgressView().tint(.white)
          } else {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
              .foregroundStyle(.white)
              .contentTransition(.symbolEffect(.replace))
          }
        }
      }
      .buttonStyle(PressScaleButtonStyle())
      .accessibilityLabel(isPlaying ? localized("Pause") : localized("Play"))
      VStack(alignment: .leading, spacing: 4) {
        TimelineView(.animation(paused: !isPlaying || reduceMotion)) { context in
          Canvas { graphics, size in
            let barWidth: CGFloat = 3
            let gap: CGFloat = 2
            for index in bars.indices {
              let played = Double(index) / Double(max(bars.count, 1)) < progress
              let scale = VoiceWaveformDisplay.amplitudeScale(
                isPlaying: isPlaying,
                reduceMotion: reduceMotion,
                time: context.date.timeIntervalSinceReferenceDate,
                index: index
              )
              let height = min(size.height, size.height * bars[index] * CGFloat(scale))
              let rect = CGRect(
                x: CGFloat(index) * (barWidth + gap),
                y: (size.height - height) / 2,
                width: barWidth,
                height: max(height, 1)
              )
              let token = played ? SysColors.primary : SysColors.outline
              graphics.fill(
                Path(roundedRect: rect, cornerRadius: barWidth / 2),
                with: .color(token.color(for: colorScheme))
              )
            }
          }
          .frame(width: waveformWidth, height: 24)
        }
        Text(Self.time(isPlaying || progress > 0 ? length * (1 - progress) : length))
          .textStyle(TextStyles.labelSmall)
          .foregroundStyle(SysColors.textSecondary)
          .monospacedDigit()
        switch viewModel.transcription(of: message) {
        case .transcribing:
          HStack(spacing: 6) {
            ProgressView().controlSize(.mini)
            Text(localized("Transcribing…"))
          }
          .textStyle(TextStyles.labelSmall)
          .foregroundStyle(SysColors.textSecondary)
        case .transcribed(let text):
          Text(text)
            .textStyle(TextStyles.bodySmall)
            .foregroundStyle(SysColors.onSurface)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(localized("Transcription: \(text)"))
        case nil:
          EmptyView()
        }
      }
      Button(action: turnSpeed) {
        Text(speedSetting.speed.label)
          .textStyle(TextStyles.labelSmall)
          .foregroundStyle(SysColors.primary)
          .monospacedDigit()
          .frame(minWidth: 36, minHeight: 24)
          .background(SysColors.primaryContainer, in: Capsule())
      }
      .buttonStyle(PressScaleButtonStyle())
      .accessibilityLabel(localized("Playback speed"))
      .accessibilityValue(speedSetting.speed.label)
    }
    .task(id: isPlaying) {
      // Follows the player while it plays.
      while isPlaying, let player {
        progress = player.duration > 0 ? player.currentTime / player.duration : 0
        if !player.isPlaying {
          isPlaying = false
          progress = 0
          releaseAudioSession()
        }
        try? await Task.sleep(for: .milliseconds(50))
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) {
      notification in
      guard Self.interruptionBegan(notification) else { return }
      if isPlaying {
        player?.pause()
        isPlaying = false
      }
      releaseAudioSession(interrupted: true)
    }
    .onDisappear {
      player?.stop()
      audioFile = nil
      releaseAudioSession()
    }
  }

  private func toggle() {
    if let player {
      if player.isPlaying {
        player.pause()
        isPlaying = false
        releaseAudioSession()
      } else {
        // Another message may have changed the speed since this one paused.
        claimAudioSession()
        player.rate = speedSetting.speed.rawValue
        player.play()
        isPlaying = true
      }
      return
    }
    Task {
      isLoading = true
      defer { isLoading = false }
      guard let file = await viewModel.file(of: message),
        let loaded = try? AVAudioPlayer(contentsOf: file.url)
      else { return }
      claimAudioSession()
      loaded.enableRate = true
      loaded.rate = speedSetting.speed.rawValue
      audioFile = file
      player = loaded
      duration = loaded.duration
      loaded.play()
      isPlaying = true
    }
  }

  private func claimAudioSession() {
    guard !holdsAudioSession, callCenter.call == nil else { return }
    VoicePlaybackAudioSession.shared.begin()
    holdsAudioSession = true
  }

  private func releaseAudioSession(interrupted: Bool = false) {
    guard holdsAudioSession else { return }
    holdsAudioSession = false
    if interrupted {
      VoicePlaybackAudioSession.shared.interrupted()
    } else {
      VoicePlaybackAudioSession.shared.end(restore: callCenter.call == nil)
    }
  }

  private static func interruptionBegan(_ notification: Notification) -> Bool {
    let value = notification.userInfo?[AVAudioSessionInterruptionTypeKey]
    let raw = (value as? NSNumber)?.uintValue ?? (value as? UInt)
    return raw == AVAudioSession.InterruptionType.began.rawValue
  }

  private func turnSpeed() {
    speedSetting.turn()
    player?.rate = speedSetting.speed.rawValue
  }

  static func time(_ seconds: TimeInterval) -> String {
    let total = max(0, Int(seconds.rounded()))
    return String(format: "%d:%02d", total / 60, total % 60)
  }
}

/// A video full screen with the system player, after it downloads.
struct VideoPlayerScreen: View {
  let url: URL
  @Environment(\.dismiss) private var dismiss
  @Environment(CallCenter.self) private var callCenter
  @State private var player: AVPlayer?

  var body: some View {
    ZStack(alignment: .topLeading) {
      Color.black.ignoresSafeArea()
      if let player {
        VideoPlayer(player: player).ignoresSafeArea()
      }
      Button {
        dismiss()
      } label: {
        Image(systemName: "xmark")
          .font(.system(size: 16, weight: .semibold))
          .foregroundStyle(.white)
          .frame(width: 40, height: 40)
          .background(.black.opacity(0.5), in: Circle())
      }
      .accessibilityLabel(localized("Close"))
      .padding(16)
    }
    .onAppear {
      if callCenter.call == nil {
        try? AVAudioSession.sharedInstance().setCategory(.playback)
      }
      let player = AVPlayer(url: url)
      self.player = player
      player.play()
    }
    .onDisappear { player?.pause() }
  }
}
