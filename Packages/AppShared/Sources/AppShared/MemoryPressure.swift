import Foundation
import OSLog

public enum MemoryPressureLevel: Sendable, Equatable {
  case warning
  case critical
}

public enum MemoryPressure {
  public static func levels() -> AsyncStream<MemoryPressureLevel> {
    AsyncStream { continuation in
      let source = DispatchSource.makeMemoryPressureSource(
        eventMask: [.warning, .critical], queue: .global(qos: .utility))
      source.setEventHandler { [weak source] in
        guard let event = source?.data else { return }
        let level = level(of: event)
        #if DEBUG && os(iOS)
          logTrim(level)
        #endif
        continuation.yield(level)
      }
      continuation.onTermination = { _ in source.cancel() }
      source.resume()
    }
  }

  #if DEBUG && os(iOS)
    private static func logTrim(_ level: MemoryPressureLevel) {
      let before = os_proc_available_memory()
      DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) {
        Logger(subsystem: "org.linagora.twake.chat", category: "Memory")
          .debug(
            "pressure \(String(describing: level), privacy: .public): available \(before, privacy: .public) bytes before the trim, \(os_proc_available_memory(), privacy: .public) after"
          )
      }
    }
  #endif

  static func level(of event: DispatchSource.MemoryPressureEvent) -> MemoryPressureLevel {
    event.contains(.critical) ? .critical : .warning
  }
}
