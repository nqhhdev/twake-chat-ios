import MatrixRustSDK
import os

public enum NotificationProcess {
  public static let lightweightRuntime = true

  public static func prepare() {
    MatrixPlatform.setUp(lightweightRuntime: lightweightRuntime)
  }
}

/// Sets up the Matrix SDK's platform (its tokio runtime and its logs). Without it, `Client.login` and
/// `Client.restoreSession` can wait forever.
public enum MatrixPlatform {
  /// Calls the SDK's `initPlatform` once per process, before any client is built. Later calls do nothing; a failure is
  /// swallowed, because the SDK then runs with whatever platform it has.
  public static func setUp(lightweightRuntime: Bool = false) {
    runtimeChoice.withLock { state in
      if !state.captured {
        state.lightweight = lightweightRuntime
        state.captured = true
      }
    }
    _ = isSetUp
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
      logLevel: logLevel, traceLogPacks: [], extraTargets: [],
      writeToStdoutOrSystem: writeToStdoutOrSystem, writeToFiles: nil, sentryConfig: nil)
    let lightweight = runtimeChoice.withLock { $0.lightweight }
    do {
      try initPlatform(config: config, useLightweightTokioRuntime: lightweight)
      return true
    } catch {
      return false
    }
  }()
}
