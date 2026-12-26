import Foundation

public struct LogRecording: Sendable {
  public static let duration: TimeInterval = 24 * 60 * 60

  public let logs: DiagnosticLogs
  let marker: URL

  public init(containerURL: URL) {
    logs = DiagnosticLogs(
      directory: containerURL.appending(path: "Logs", directoryHint: .isDirectory))
    marker = containerURL.appending(path: "record-logs-until", directoryHint: .notDirectory)
  }

  public static func inAppGroup(_ group: AppGroupContainer = AppGroupContainer()) -> LogRecording? {
    group.containerURL().map(LogRecording.init(containerURL:))
  }

  public func isOn(now: Date = Date()) -> Bool {
    guard let text = try? String(contentsOf: marker, encoding: .utf8),
      let seconds = TimeInterval(text)
    else { return false }
    let left = seconds - now.timeIntervalSince1970
    return left > 0 && left <= Self.duration
  }

  public func start(now: Date = Date()) {
    let end = now.addingTimeInterval(Self.duration).timeIntervalSince1970
    #if os(iOS)
      let options: Data.WritingOptions = [
        .atomic, .completeFileProtectionUntilFirstUserAuthentication,
      ]
    #else
      let options: Data.WritingOptions = [.atomic]
    #endif
    guard (try? Data(String(end).utf8).write(to: marker, options: options)) != nil else { return }
    BackupExclusion.exclude(marker)
    _ = logs.prepare()
  }

  public func stop() {
    try? FileManager.default.removeItem(at: marker)
    try? FileManager.default.removeItem(at: logs.directory)
  }

  public func expire(now: Date = Date()) {
    if !isOn(now: now) { stop() }
  }
}
