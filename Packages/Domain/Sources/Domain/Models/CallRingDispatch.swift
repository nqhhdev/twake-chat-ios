import Foundation

public enum CallRingDelivery: Sendable, Equatable {
  case ringing
  case answeredElsewhere
  case remoteEnded
  case failed
}

public enum CallRingEnd: Sendable, Equatable {
  case unanswered
  case failed
  case remoteEnded
  case answeredElsewhere
  case declinedElsewhere
}

public struct ReportedCall: Sendable, Equatable {
  public let id: UUID
  public let handle: String
  public let callerName: String
  public let hasVideo: Bool
  public let deadline: ContinuousClock.Instant
  public let remaining: TimeInterval
  public let accountUserId: String?

  public init(
    id: UUID, handle: String, callerName: String, hasVideo: Bool,
    deadline: ContinuousClock.Instant, remaining: TimeInterval, accountUserId: String? = nil
  ) {
    self.id = id
    self.handle = handle
    self.callerName = callerName
    self.hasVideo = hasVideo
    self.deadline = deadline
    self.remaining = remaining
    self.accountUserId = accountUserId
  }
}

@MainActor
public protocol CallRingProviding: AnyObject {
  func reportIncoming(_ call: ReportedCall) async throws
  func end(_ id: UUID, reason: CallRingEnd)
}

@MainActor
public final class CallRingDispatcher {
  private struct Slot {
    let eventId: String
    let roomId: String
    let ring: CallRing
    let callId: UUID
    var active: Bool
    var shown = false
    var endedEarly: CallRingEnd?
    let deadline: ContinuousClock.Instant
    let forgetAfter: ContinuousClock.Instant
  }

  private static let capacity = 64
  private static let retention: Duration = .seconds(10 * 60)

  private let provider: any CallRingProviding
  private let wall: @MainActor () -> Date
  private let monotonic: @MainActor () -> ContinuousClock.Instant
  private let automatic: Bool
  private let clock: any Clock<Duration>
  private var byEvent: [String: Slot] = [:]
  private var byCall: [UUID: String] = [:]
  private var order: [String] = []
  private var timers: [UUID: Task<Void, Never>] = [:]
  private var acknowledgements: Set<UUID> = []
  public var onFinished: (@MainActor (CallRing, CallRingEnd?) -> Void)?

  public init(
    provider: any CallRingProviding,
    wall: @escaping @MainActor () -> Date = { Date() },
    monotonic: @escaping @MainActor () -> ContinuousClock.Instant = { ContinuousClock.now },
    automatic: Bool = true,
    clock: any Clock<Duration> = ContinuousClock()
  ) {
    self.provider = provider
    self.wall = wall
    self.monotonic = monotonic
    self.automatic = automatic
    self.clock = clock
  }

  public func reportIncoming(_ ring: CallRing) async -> CallRingDelivery {
    let now = monotonic()
    purge(at: now)
    if byEvent[ring.eventId] != nil { return .answeredElsewhere }
    guard let life = ring.lifetime(at: wall(), monotonic: now) else { return .remoteEnded }
    if byEvent.values.contains(where: { $0.roomId == ring.roomId && $0.active }) {
      return .answeredElsewhere
    }
    while order.count >= Self.capacity, let oldest = order.first {
      remove(oldest)
    }
    let id = UUID()
    let slot = Slot(
      eventId: ring.eventId, roomId: ring.roomId, ring: ring, callId: id, active: true,
      deadline: life.deadline, forgetAfter: now.advanced(by: Self.retention))
    byEvent[ring.eventId] = slot
    byCall[id] = ring.eventId
    order.append(ring.eventId)
    let call = ReportedCall(
      id: id, handle: ring.roomId, callerName: ring.roomName, hasVideo: !ring.isVoice,
      deadline: life.deadline, remaining: life.remaining, accountUserId: ring.accountUserId)
    do {
      try await provider.reportIncoming(call)
    } catch {
      remove(ring.eventId)
      return .failed
    }
    byEvent[ring.eventId]?.shown = true
    if let reason = byEvent[ring.eventId]?.endedEarly {
      provider.end(id, reason: reason)
    } else if byEvent[ring.eventId]?.active != true {
      return .ringing
    } else if life.remaining == 0 {
      finish(id, reason: .unanswered)
    } else if automatic {
      arm(id, after: life.remaining)
    }
    return .ringing
  }

  public func acknowledge(_ ring: CallRing, as delivery: CallRingDelivery) async {
    let reason: CallRingEnd =
      delivery == .answeredElsewhere ? .answeredElsewhere : .remoteEnded
    let id = UUID()
    acknowledgements.insert(id)
    let now = monotonic()
    let call = ReportedCall(
      id: id, handle: ring.roomId, callerName: ring.roomName, hasVideo: !ring.isVoice,
      deadline: now, remaining: 0, accountUserId: ring.accountUserId)
    try? await provider.reportIncoming(call)
    provider.end(id, reason: reason)
  }

  public var ringingRings: [CallRing] {
    order.compactMap { byEvent[$0] }.filter(\.active).map(\.ring)
  }

  public func isRinging(eventId: String) -> Bool {
    byEvent[eventId]?.active == true
  }

  public func consumeAcknowledgement(_ id: UUID) -> Bool {
    acknowledgements.remove(id) != nil
  }

  public func ring(forCall id: UUID) -> CallRing? {
    guard let eventId = byCall[id] else { return nil }
    return byEvent[eventId]?.ring
  }

  public func isActive(_ id: UUID) -> Bool {
    guard let eventId = byCall[id], let slot = byEvent[eventId] else { return false }
    return slot.active
  }

  @discardableResult
  public func decline(_ id: UUID) -> CallRing? {
    guard let eventId = byCall[id], var slot = byEvent[eventId], slot.active else { return nil }
    slot.active = false
    byEvent[eventId] = slot
    timers[id]?.cancel()
    timers[id] = nil
    onFinished?(slot.ring, nil)
    return slot.ring
  }

  @discardableResult
  public func answer(_ id: UUID) -> CallRing? {
    guard let ring = decline(id) else { return nil }
    byCall.removeValue(forKey: id)
    return ring
  }

  public func endRoom(_ roomId: String) {
    let ids = byEvent.values.filter { $0.roomId == roomId && $0.active }.map(\.callId)
    for id in ids { finish(id, reason: .remoteEnded) }
  }

  public func end(eventId: String, reason: CallRingEnd) {
    guard let slot = byEvent[eventId], slot.active else { return }
    finish(slot.callId, reason: reason)
  }

  public func reset() {
    acknowledgements.removeAll()
    let active = byEvent.values.filter(\.active).map(\.callId)
    for id in active { _ = decline(id) }
  }

  public func expireDue() {
    let now = monotonic()
    let due = byEvent.values.filter { $0.active && $0.deadline <= now }.map(\.callId)
    for id in due { finish(id, reason: .unanswered) }
  }

  private func arm(_ id: UUID, after seconds: TimeInterval) {
    timers[id] = clock.after(.seconds(seconds)) { [weak self] in
      self?.finish(id, reason: .unanswered)
    }
  }

  private func finish(_ id: UUID, reason: CallRingEnd) {
    guard let eventId = byCall[id], var slot = byEvent[eventId], slot.active else { return }
    slot.active = false
    if !slot.shown { slot.endedEarly = reason }
    byEvent[eventId] = slot
    timers[id]?.cancel()
    timers[id] = nil
    onFinished?(slot.ring, reason)
    if slot.shown { provider.end(id, reason: reason) }
  }

  private func purge(at now: ContinuousClock.Instant) {
    for eventId in byEvent.values.filter({ !$0.active && $0.forgetAfter <= now }).map(\.eventId) {
      remove(eventId)
    }
  }

  private func remove(_ eventId: String) {
    guard let slot = byEvent.removeValue(forKey: eventId) else { return }
    byCall.removeValue(forKey: slot.callId)
    order.removeAll { $0 == eventId }
    timers[slot.callId]?.cancel()
    timers[slot.callId] = nil
  }
}
