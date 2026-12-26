import AppShared
import MatrixRustSDK
import os

public enum NotificationProcess {
  public static let isNotificationExtension = true

  static func runtimeRequest() -> Bool {
    MatrixPlatform.usesLightweightRuntime(notificationExtension: isNotificationExtension)
  }

  public static func prepare() {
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

  public static func restartLogFiles() {
    guard isSetUp, let files = fileConfiguration() else { return }
    try? reloadTracingFileWriter(configuration: files)
  }

  private static func fileConfiguration() -> TracingFileConfiguration? {
    let source: LogSource =
      runtimeChoice.withLock { $0.lightweight } ? .notificationExtension : .app
    guard let logs = DiagnosticLogs.inAppGroup(), logs.prepare() else { return nil }
    return TracingFileConfiguration(
      path: logs.directory.path(percentEncoded: false), filePrefix: source.rawValue,
      fileSuffix: nil, maxTotalSizeBytes: UInt64(source.maxBytes),
      maxAgeSeconds: UInt64(DiagnosticLogs.maxAge))
  }

  private struct RuntimeChoice: Sendable {
    var lightweight = false
    var captured = false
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
    let config = TracingConfiguration(
      logLevel: logLevel, traceLogPacks: [], extraTargets: [DebugLog.target],
      writeToStdoutOrSystem: writeToStdoutOrSystem, writeToFiles: fileConfiguration(),
      sentryConfig: nil)
    let lightweight = runtimeChoice.withLock { $0.lightweight }
    do {
      try initPlatform(config: config, useLightweightTokioRuntime: lightweight)
      return true
    } catch {
      return false
    }
  }()
}
