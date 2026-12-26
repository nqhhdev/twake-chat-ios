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
  @State private var unsentKey = UUID().uuidString
  private let speedSetting = PlaybackSpeedSetting.shared
  private let bars: [CGFloat]

  init(message: TimelineMessage, viewModel: RoomViewModel) {
    self.message = message
    self.viewModel = viewModel
    let seed = message.eventId ?? message.transactionId ?? message.senderId
    _ = VoiceWaveformMemory.shared
    bars = VoiceWaveformCache.shared.heights(seed: seed, waveform: message.voice?.waveform ?? [])
      .map {
        CGFloat($0)
      }
  }

  private var player: VoiceMessagePlayer { callCenter.voicePlayer }
  private var key: String { message.eventId ?? message.transactionId ?? unsentKey }
  private var isCurrent: Bool { player.messageId == key }
  private var isLoading: Bool { player.loadingId == key }
  private var isPlaying: Bool { isCurrent && player.isPlaying }
  private var progress: Double { isCurrent ? player.progress : 0 }

  private var length: TimeInterval {
    isCurrent && player.duration > 0 ? player.duration : message.voice?.duration ?? 0
  }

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
              let token = played ? SysColors.primary : SurfaceColors.waveformRest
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
          .foregroundStyle(SurfaceColors.secondaryText)
          .monospacedDigit()
        switch viewModel.transcription(of: message) {
        case .transcribing:
          HStack(spacing: 6) {
            ProgressView().controlSize(.mini)
            Text(localized("Transcribing…"))
          }
          .textStyle(TextStyles.labelSmall)
          .foregroundStyle(SurfaceColors.secondaryText)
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
          .foregroundStyle(SurfaceColors.accent)
          .monospacedDigit()
          .frame(minWidth: 36, minHeight: 24)
          .background(SysColors.primaryContainer, in: Capsule())
      }
      .buttonStyle(PressScaleButtonStyle())
      .accessibilityLabel(localized("Playback speed"))
      .accessibilityValue(speedSetting.speed.label)
    }
    .task(id: isPlaying) {
      while isPlaying, !Task.isCancelled {
        player.tick()
        try? await Task.sleep(for: .milliseconds(50))
      }
    }
  }

  private func toggle() {
    Task {
      let played = await player.toggle(
        viewModel.voiceTrack(of: message, id: key), rate: speedSetting.speed.rawValue)
      if !played { viewModel.showToast(localized("Voice messages are paused during a call")) }
    }
  }

  private func turnSpeed() {
    speedSetting.turn()
    if isCurrent { player.setRate(speedSetting.speed.rawValue) }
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
  @State private var holdsAudio = false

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
      callCenter.voicePlayer.stop()
      let player = AVPlayer(url: url)
      self.player = player
      holdsAudio = callCenter.audio.beginPlayback { player.pause() }
      player.play()
    }
    .onDisappear {
      player?.pause()
      if holdsAudio { callCenter.audio.endPlayback() }
      holdsAudio = false
    }
  }
}
