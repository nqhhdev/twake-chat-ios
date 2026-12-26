import Foundation

public actor LogRecordingTimer {
  private let recording: LogRecording
  private let clock: any Clock<Duration>
  private let now: @Sendable () -> Date
  private(set) var waiting: Task<Void, Never>?

  public init(
    recording: LogRecording, clock: any Clock<Duration> = ContinuousClock(),
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.recording = recording
    self.clock = clock
    self.now = now
  }

  public func refresh() {
    waiting?.cancel()
    waiting = nil
    let date = now()
    recording.expire(now: date)
    guard case .on(let end) = recording.check(now: date) else { return }
    let left = Duration.seconds(end.timeIntervalSince(date))
    waiting = Task { [clock] in
      guard (try? await clock.sleep(for: left)) != nil, !Task.isCancelled else { return }
      self.refresh()
    }
  }
}
