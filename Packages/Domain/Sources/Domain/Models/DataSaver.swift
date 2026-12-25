import Foundation

public enum MediaAutoDownload: String, Sendable, Equatable, CaseIterable {
  case wifiOnly, wifiAndCellular, never

  public static let standard = MediaAutoDownload.wifiAndCellular
}

public struct NetworkConditions: Sendable, Equatable {
  public var isExpensive: Bool
  public var isConstrained: Bool

  public init(isExpensive: Bool = false, isConstrained: Bool = false) {
    self.isExpensive = isExpensive
    self.isConstrained = isConstrained
  }
}

public struct NetworkPolicy: Sendable, Equatable {
  public var autoDownload: MediaAutoDownload
  public var conditions: NetworkConditions

  public init(
    autoDownload: MediaAutoDownload = .standard,
    conditions: NetworkConditions = NetworkConditions()
  ) {
    self.autoDownload = autoDownload
    self.conditions = conditions
  }

  public var downloadsMedia: Bool {
    if conditions.isConstrained { return false }
    return switch autoDownload {
    case .wifiAndCellular: true
    case .wifiOnly: !conditions.isExpensive
    case .never: false
    }
  }

  public var pollsPresence: Bool { !conditions.isConstrained }
}

public protocol MediaDownloadSettingsStore: Sendable {
  func load() -> MediaAutoDownload
  func save(_ autoDownload: MediaAutoDownload)
}

@MainActor
public final class DataSaver {
  public private(set) var policy: NetworkPolicy
  private let store: (any MediaDownloadSettingsStore)?
  private var kept: Set<String> = []
  private var observers: [UUID: AsyncStream<NetworkPolicy>.Continuation] = [:]

  public init(store: (any MediaDownloadSettingsStore)? = nil) {
    self.store = store
    policy = NetworkPolicy(autoDownload: store?.load() ?? .standard)
  }

  public var autoDownload: MediaAutoDownload {
    get { policy.autoDownload }
    set {
      guard newValue != policy.autoDownload else { return }
      store?.save(newValue)
      policy.autoDownload = newValue
      publish()
    }
  }

  public func update(_ conditions: NetworkConditions) {
    guard conditions != policy.conditions else { return }
    policy.conditions = conditions
    publish()
  }

  public func keep(_ source: String) {
    kept.insert(source)
  }

  public func isKept(_ source: String) -> Bool {
    kept.contains(source)
  }

  public func changes() -> AsyncStream<NetworkPolicy> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: NetworkPolicy.self, bufferingPolicy: .bufferingNewest(1))
    let id = UUID()
    observers[id] = continuation
    continuation.onTermination = { [weak self] _ in
      Task { @MainActor in self?.observers[id] = nil }
    }
    continuation.yield(policy)
    return stream
  }

  private func publish() {
    for observer in observers.values { observer.yield(policy) }
  }
}
