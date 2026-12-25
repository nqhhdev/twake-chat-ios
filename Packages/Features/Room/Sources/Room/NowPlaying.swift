import MediaPlayer
import UIKit

public struct NowPlayingInfo: Equatable, Sendable {
  public var title: String
  public var subtitle: String?
  public var picture: Data?
  public var duration: TimeInterval
  public var elapsed: TimeInterval
  public var rate: Float
  public var canSkip: Bool
}

public enum NowPlayingCommand: Equatable, Sendable {
  case play
  case pause
  case toggle
  case next
  case seek(TimeInterval)
}

@MainActor
public protocol NowPlayingPresenting: AnyObject {
  func show(_ info: NowPlayingInfo, onCommand: @escaping @MainActor (NowPlayingCommand) -> Void)
  func clear()
}

public final class SystemNowPlaying: NowPlayingPresenting {
  private var targets: [(command: MPRemoteCommand, target: Any)] = []
  private var onCommand: (@MainActor (NowPlayingCommand) -> Void)?

  public init() {}

  public func show(
    _ info: NowPlayingInfo, onCommand: @escaping @MainActor (NowPlayingCommand) -> Void
  ) {
    self.onCommand = onCommand
    let commands = MPRemoteCommandCenter.shared()
    if targets.isEmpty {
      add(commands.playCommand) { _ in .play }
      add(commands.pauseCommand) { _ in .pause }
      add(commands.togglePlayPauseCommand) { _ in .toggle }
      add(commands.nextTrackCommand) { _ in .next }
      add(commands.changePlaybackPositionCommand) { event in
        (event as? MPChangePlaybackPositionCommandEvent).map { .seek($0.positionTime) }
      }
    }
    commands.nextTrackCommand.isEnabled = info.canSkip
    var values: [String: Any] = [
      MPMediaItemPropertyTitle: info.title,
      MPMediaItemPropertyPlaybackDuration: info.duration,
      MPNowPlayingInfoPropertyElapsedPlaybackTime: info.elapsed,
      MPNowPlayingInfoPropertyPlaybackRate: Double(info.rate),
    ]
    values[MPMediaItemPropertyArtist] = info.subtitle
    if let image = info.picture.flatMap(UIImage.init(data:)) {
      values[MPMediaItemPropertyArtwork] = Self.artwork(image)
    }
    MPNowPlayingInfoCenter.default().nowPlayingInfo = values
  }

  public func clear() {
    for entry in targets {
      entry.command.removeTarget(entry.target)
      entry.command.isEnabled = false
    }
    targets = []
    onCommand = nil
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
  }

  private func add(
    _ command: MPRemoteCommand,
    _ value: @escaping @Sendable (MPRemoteCommandEvent) -> NowPlayingCommand?
  ) {
    command.isEnabled = true
    let target = command.addTarget { @Sendable [weak self] event in
      guard let received = value(event) else { return .commandFailed }
      Task { @MainActor in self?.onCommand?(received) }
      return .success
    }
    targets.append((command, target))
  }

  nonisolated private static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
    MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
  }
}
