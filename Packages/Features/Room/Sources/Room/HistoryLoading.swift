import Foundation

public struct HistoryLoading: Sendable, Equatable {
  public static let maxUnshownPages = 20

  /// Pages loaded in a row to fill a short timeline before it pauses and offers "Load earlier messages".
  public var maxAutomaticPages: Int
  /// Failed pages in a row before it pauses.
  public var maxFailures: Int
  /// The wait between two pages, and after a failed one.
  public var pause: Duration
  public var pauseAfterFailure: Duration
  public var maxEmptyPagesAtTop: Int

  public init(
    maxAutomaticPages: Int = 3, maxFailures: Int = 3, pause: Duration = .milliseconds(250),
    pauseAfterFailure: Duration = .seconds(3), maxEmptyPagesAtTop: Int = maxUnshownPages
  ) {
    self.maxAutomaticPages = maxAutomaticPages
    self.maxFailures = maxFailures
    self.pause = pause
    self.pauseAfterFailure = pauseAfterFailure
    self.maxEmptyPagesAtTop = maxEmptyPagesAtTop
  }
}
