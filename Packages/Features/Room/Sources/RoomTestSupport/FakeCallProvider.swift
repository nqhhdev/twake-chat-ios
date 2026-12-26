import Domain
import Foundation

@MainActor
public final class FakeCallProvider: CallProviding {
  public enum Action: Equatable, Sendable {
    case incoming(UUID, CallProviderUpdate?)
    case updated(UUID, CallProviderUpdate)
    case startedConnecting(UUID)
    case connected(UUID)
    case ended(UUID, CallRingEnd)
    case start(UUID, CallProviderUpdate)
    case end(UUID)
    case muted(UUID, Bool)
    case listsCallsInRecents(Bool)
  }

  public weak var events: (any CallProviderEvents)?
  public private(set) var actions: [Action] = []
  public var endRequestFails = false
  public var muteRequestFails = false
  private var waiters: [(matches: (Action) -> Bool, resume: (Action) -> Void)] = []

  public init() {}

  public var incomingIds: [UUID] {
    actions.compactMap {
      if case .incoming(let id, _) = $0 { id } else { nil }
    }
  }

  public var startedIds: [UUID] {
    actions.compactMap {
      if case .start(let id, _) = $0 { id } else { nil }
    }
  }

  public func endReasons(of id: UUID) -> [CallRingEnd] {
    actions.compactMap {
      if case .ended(id, let reason) = $0 { reason } else { nil }
    }
  }

  public func first(where matches: @escaping (Action) -> Bool) async -> Action {
    if let found = actions.first(where: matches) { return found }
    return await withCheckedContinuation { continuation in
      waiters.append((matches, { continuation.resume(returning: $0) }))
    }
  }

  public func answer(_ id: UUID) { events?.providerAnswered(id) }

  public func end(_ id: UUID) { events?.providerEnded(id) }

  public func activateAudio() { events?.providerActivatedAudio() }

  public func deactivateAudio() { events?.providerDeactivatedAudio() }

  public func reportIncoming(_ id: UUID, update: CallProviderUpdate?) async throws {
    record(.incoming(id, update))
  }

  public func reportUpdated(_ id: UUID, update: CallProviderUpdate) {
    record(.updated(id, update))
  }

  public func reportStartedConnecting(_ id: UUID) { record(.startedConnecting(id)) }

  public func reportConnected(_ id: UUID) { record(.connected(id)) }

  public func reportEnded(_ id: UUID, reason: CallRingEnd) { record(.ended(id, reason)) }

  public func requestStart(_ id: UUID, update: CallProviderUpdate) async throws {
    record(.start(id, update))
  }

  public func requestEnd(_ id: UUID) async throws {
    if endRequestFails { throw CancellationError() }
    record(.end(id))
    events?.providerEnded(id)
  }

  public func requestMuted(_ id: UUID, muted: Bool) async throws {
    record(.muted(id, muted))
    if muteRequestFails { throw CancellationError() }
  }

  public func setListsCallsInRecents(_ lists: Bool) {
    record(.listsCallsInRecents(lists))
  }

  private func record(_ action: Action) {
    actions.append(action)
    let ready = waiters.filter { $0.matches(action) }
    waiters.removeAll { $0.matches(action) }
    for waiter in ready { waiter.resume(action) }
  }
}
