import Foundation

public final class SyncStateBroadcast: @unchecked Sendable {
  private let lock = NSLock()
  private var listeners: [UUID: AsyncStream<SyncState>.Continuation] = [:]
  private var latest: SyncState?

  public init() {}

  public func states() -> AsyncStream<SyncState> {
    AsyncStream { continuation in
      let id = UUID()
      self.lock.lock()
      self.listeners[id] = continuation
      let latest = self.latest
      self.lock.unlock()
      if let latest { continuation.yield(latest) }
      continuation.onTermination = { [weak self] _ in
        guard let self else { return }
        self.lock.lock()
        self.listeners[id] = nil
        self.lock.unlock()
      }
    }
  }

  public func send(_ state: SyncState) {
    lock.lock()
    latest = state
    let listeners = Array(self.listeners.values)
    lock.unlock()
    for listener in listeners { listener.yield(state) }
  }
}

public enum SyncState: Sendable, Equatable {
  case idle
  case running
  case terminated
  case error
  case offline
}

public enum ConnectionBanner: Sendable, Equatable {
  case hidden
  case connecting
  case offline

  public static let revealDelay: Duration = .seconds(2)

  public static func immediate(pathOffline: Bool, sync: SyncState?) -> ConnectionBanner {
    if pathOffline { return .offline }
    switch sync {
    case .offline: return .offline
    case .error, .idle: return .connecting
    case .running, .terminated, .none: return .hidden
    }
  }
}
