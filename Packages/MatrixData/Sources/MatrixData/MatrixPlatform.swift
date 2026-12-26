import AppShared
import Foundation
import MatrixRustSDK
import os

public enum NotificationProcess {
  public static let isNotificationExtension = true

  static func runtimeRequest() -> Bool {
    MatrixPlatform.usesLightweightRuntime(notificationExtension: isNotificationExtension)
  }

  public static func prepare() {
    LogRecording.inAppGroup()?.expire()
    MatrixPlatform.begin(lightweight: runtimeRequest())
  }
}

/// Sets up the Matrix SDK's platform (its tokio runtime and its logs). Without it, `Client.login` and
/// `Client.restoreSession` can wait forever.
public enum MatrixPlatform {
  /// Calls the SDK's `initPlatform` once per process, before any client is built. Later calls do nothing; a failure is
  /// swallowed, because the SDK then runs with whatever platform it has.
  public static func setUp() {
    begin(lightweight: appRuntimeRequest())
  }

  static func appRuntimeRequest() -> Bool {
    usesLightweightRuntime(notificationExtension: false)
  }

  static func usesLightweightRuntime(notificationExtension: Bool) -> Bool {
    notificationExtension
  }

  static func begin(lightweight: Bool) {
    runtimeChoice.withLock { state in
      if !state.captured {
        state.lightweight = lightweight
        state.captured = true
      }
    }
    _ = isSetUp
  }

  public static var hasLogFileWriter: Bool {
    runtimeChoice.withLock { $0.writesFiles }
  }

  public static func restartLogFiles() {
    guard hasLogFileWriter, let files = fileConfiguration() else { return }
    try? reloadTracingFileWriter(configuration: files)
  }

  static func fileConfiguration(
    lightweight: Bool, recording: LogRecording?, now: Date = Date()
  ) -> TracingFileConfiguration? {
    guard let recording else { return nil }
    recording.expire(now: now)
    guard recording.isOn(now: now), recording.logs.prepare() else { return nil }
    let source: LogSource = lightweight ? .notificationExtension : .app
    return TracingFileConfiguration(
      path: recording.logs.directory.path(percentEncoded: false), filePrefix: source.rawValue,
      fileSuffix: nil, maxTotalSizeBytes: UInt64(source.maxBytes),
      maxAgeSeconds: UInt64(DiagnosticLogs.maxAge))
  }

  private static func fileConfiguration() -> TracingFileConfiguration? {
    fileConfiguration(
      lightweight: runtimeChoice.withLock { $0.lightweight }, recording: .inAppGroup())
  }

  private struct RuntimeChoice: Sendable {
    var lightweight = false
    var captured = false
    var writesFiles = false
  }

  private static let runtimeChoice = OSAllocatedUnfairLock(initialState: RuntimeChoice())

  /// Swift runs a static `let` initializer once, safely across threads, so `initPlatform` is reached once.
  private static let isSetUp: Bool = {
    #if DEBUG
      let logLevel = LogLevel.info
      let writeToStdoutOrSystem = true
    #else
      let logLevel = LogLevel.warn
      let writeToStdoutOrSystem = false
    #endif
    // No trace log packs and no level below info: the SDK's logs then carry no message content.
    let files = fileConfiguration()
    let config = TracingConfiguration(
      logLevel: logLevel, traceLogPacks: [], extraTargets: [DebugLog.target],
      writeToStdoutOrSystem: writeToStdoutOrSystem, writeToFiles: files,
      sentryConfig: nil)
    let lightweight = runtimeChoice.withLock { $0.lightweight }
    do {
      try initPlatform(config: config, useLightweightTokioRuntime: lightweight)
      runtimeChoice.withLock { $0.writesFiles = files != nil }
      if files != nil { LogRecording.inAppGroup()?.expire() }
      return true
    } catch {
      return false
    }
  }()
}
