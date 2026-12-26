import Foundation

public struct LogRecording: Sendable {
  public enum Status: Sendable, Equatable {
    case on(until: Date)
    case off
    case unreadable
  }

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

  public func check(now: Date = Date()) -> Status {
    let text: String
    do {
      text = try String(contentsOf: marker, encoding: .utf8)
    } catch {
      let exists = FileManager.default.fileExists(atPath: marker.path(percentEncoded: false))
      return exists ? .unreadable : .off
    }
    let times = text.split(separator: " ").compactMap { TimeInterval($0) }
    let seconds = now.timeIntervalSince1970
    guard times.count == 2, seconds >= times[0], seconds >= times[1],
      seconds - times[0] < Self.duration
    else {
      try? FileManager.default.removeItem(at: marker)
      return .off
    }
    if seconds > times[1] { overwrite(start: times[0], latest: seconds) }
    return .on(until: Date(timeIntervalSince1970: times[0] + Self.duration))
  }

  public func isOn(now: Date = Date()) -> Bool {
    if case .on = check(now: now) { true } else { false }
  }

  public func start(now: Date = Date()) {
    let seconds = now.timeIntervalSince1970
    #if os(iOS)
      let options: Data.WritingOptions = [
        .atomic, .completeFileProtectionUntilFirstUserAuthentication,
      ]
    #else
      let options: Data.WritingOptions = [.atomic]
    #endif
    let data = Self.record(start: seconds, latest: seconds)
    guard (try? data.write(to: marker, options: options)) != nil else { return }
    BackupExclusion.exclude(marker)
    _ = logs.prepare()
  }

  public func stop() {
    try? FileManager.default.removeItem(at: marker)
    try? FileManager.default.removeItem(at: logs.directory)
  }

  public func expire(now: Date = Date()) {
    if check(now: now) == .off { stop() }
  }

  private func overwrite(start: TimeInterval, latest: TimeInterval) {
    guard let handle = try? FileHandle(forWritingTo: marker) else { return }
    defer { try? handle.close() }
    try? handle.write(contentsOf: Self.record(start: start, latest: latest))
  }

  private static func record(start: TimeInterval, latest: TimeInterval) -> Data {
    let floored = [start, latest].map { ($0 * 1000).rounded(.down) / 1000 }
    return Data(String(format: "%017.3f %017.3f", floored[0], floored[1]).utf8)
  }
}
