import Foundation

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
        continuation.yield(level(of: event))
      }
      continuation.onTermination = { _ in source.cancel() }
      source.resume()
    }
  }

  static func level(of event: DispatchSource.MemoryPressureEvent) -> MemoryPressureLevel {
    event.contains(.critical) ? .critical : .warning
  }
}
