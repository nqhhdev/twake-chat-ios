import AVFoundation
import Domain
import Foundation

public enum CallAnswerEnd: Sendable, Equatable {
  case endedBySystem
  case failed
  case expired
}

@MainActor
public final class CallKitReporter: NSObject, CallSystemReporting {
  public static let answerTimeout: Duration = .seconds(30)

  public var onEndedBySystem: (@MainActor (UUID) -> Void)?
  public var onMicrophoneMuted: (@MainActor (Bool) -> Void)?
  public var onOutputRoute: (@MainActor (CallOutputRoute) -> Void)?
  public var onAnswer: (@MainActor (CallRing) -> Void)? {
    didSet { deliverHeldAnswers() }
  }
  public var onDecline: (@MainActor (CallRing) -> Void)? {
    didSet { deliverHeldDeclines() }
  }
  public var onRinging: (@MainActor (CallRing) -> Void)? {
    didSet { deliverHeldRinging() }
  }
  public var onIncomingEnded: (@MainActor (String) -> Void)?
  public var onAnswerEnded: (@MainActor (CallRing, CallAnswerEnd) -> Void)?
  private let provider: any CallProviding
  private let clock: any Clock<Duration>
  private let rings: CallRingDispatcher
  private var endingFromApp: Set<UUID> = []
  private var lifecycle = IncomingCallLifecycle()
  private var expiries: [UUID: Task<Void, Never>] = [:]
  private var heldAnswers: [(id: UUID, ring: CallRing)] = []
  private var heldDeclines: [CallRing] = []
  private var heldRinging: [CallRing] = []
  public private(set) var answerCount = 0
  private var callId: UUID?

  public init(provider: any CallProviding, clock: any Clock<Duration> = ContinuousClock()) {
    self.provider = provider
    self.clock = clock
    rings = CallRingDispatcher(provider: RingAdapter(provider: provider), clock: clock)
    super.init()
    rings.onFinished = { [weak self] roomId in
      self?.onIncomingEnded?(roomId)
    }
    provider.events = self
    NotificationCenter.default.addObserver(
      self, selector: #selector(routeChanged), name: AVAudioSession.routeChangeNotification,
      object: AVAudioSession.sharedInstance())
  }

  @objc nonisolated private func routeChanged() {
    Task { @MainActor in
      publishCurrentRoute()
    }
  }

  private func publishCurrentRoute() {
    onOutputRoute?(currentOutputRoute())
  }

  @discardableResult
  public func reportIncoming(_ ring: CallRing) async -> CallRingDelivery {
    let delivery = await rings.reportIncoming(ring)
    if delivery == .ringing {
      if let onRinging {
        onRinging(ring)
      } else {
        heldRinging.append(ring)
      }
    }
    return delivery
  }

  public func isRinging(_ ring: CallRing) -> Bool {
    rings.isRinging(eventId: ring.eventId)
  }

  public func acknowledgePush(_ ring: CallRing, as delivery: CallRingDelivery) async {
    await rings.acknowledge(ring, as: delivery)
  }

  public func reportUnusable() async {
    let id = UUID()
    try? await provider.reportIncoming(id, update: nil)
    provider.reportEnded(id, reason: .failed)
  }

  public func pendingAnswer(roomId: String) -> UUID? {
    lifecycle.pendingId(roomId: roomId)
  }

  public func answerFailed(_ id: UUID) {
    abandonAnswer(id, as: .failed)
  }

  public func endIncoming(roomId: String) {
    rings.endRoom(roomId)
  }

  public func reportStarted(_ id: UUID, roomId: String, title: String) async {
    callId = id
    if let systemId = lifecycle.join(id, roomId: roomId) {
      cancelExpiry(systemId)
      return
    }
    let update = CallProviderUpdate(handle: roomId, title: title, hasVideo: true)
    try? await provider.requestStart(id, update: update)
    provider.reportUpdated(id, update: update)
    provider.reportStartedConnecting(id)
  }

  public func reportConnected(_ id: UUID) {
    guard !lifecycle.isAnswered(id) else { return }
    provider.reportConnected(id)
  }

  public func reportEnded(_ id: UUID) async {
    if callId == id { callId = nil }
    let systemId = lifecycle.systemId(for: id)
    lifecycle.end(id)
    endingFromApp.insert(systemId)
    do {
      try await provider.requestEnd(systemId)
    } catch {
      endingFromApp.remove(systemId)
      provider.reportEnded(systemId, reason: .remoteEnded)
    }
    deactivateAudioIfIdle()
  }

  static func activateAudio(video: Bool = true) {
    let plan = CallAudioPlan(video: video)
    let session = AVAudioSession.sharedInstance()
    var options: AVAudioSession.CategoryOptions = [.allowBluetoothA2DP]
    if plan.usesSpeaker { options.insert(.defaultToSpeaker) }
    try? session.setCategory(
      .playAndRecord, mode: plan.video ? .videoChat : .voiceChat, options: options)
    try? session.setActive(true)
  }

  public func reportMicrophoneMuted(_ muted: Bool) {
    guard let callId else { return }
    let systemId = lifecycle.systemId(for: callId)
    let provider = provider
    Task { try? await provider.requestMuted(systemId, muted: muted) }
  }

  public func applyOutputRoute(_ route: CallOutputRoute) {
    let session = AVAudioSession.sharedInstance()
    switch route {
    case .speaker:
      try? session.setPreferredInput(nil)
      try? session.overrideOutputAudioPort(.speaker)
    case .earpiece:
      try? session.setPreferredInput(nil)
      try? session.overrideOutputAudioPort(.none)
    case .bluetooth:
      try? session.overrideOutputAudioPort(.none)
      let input = session.availableInputs?.first {
        CallOutputRoute.matching(portTypes: [$0.portType.rawValue]) == .bluetooth
      }
      try? session.setPreferredInput(input)
    }
  }

  public func currentOutputRoute() -> CallOutputRoute {
    CallOutputRoute.matching(
      portTypes: AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType.rawValue))
  }

  static func deactivateAudio() {
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }

  private func deactivateAudioIfIdle() {
    guard callId == nil, !lifecycle.isAwaitingJoin else { return }
    Self.deactivateAudio()
  }

  private func abandonAnswer(_ id: UUID, as end: CallAnswerEnd) {
    guard let ring = lifecycle.abandon(id) else { return }
    cancelExpiry(id)
    if end != .endedBySystem { provider.reportEnded(id, reason: .failed) }
    deactivateAudioIfIdle()
    onAnswerEnded?(ring, end)
  }

  private func cancelExpiry(_ id: UUID) {
    expiries.removeValue(forKey: id)?.cancel()
  }

  private func deliverHeldRinging() {
    guard let onRinging else { return }
    let held = heldRinging.filter(isRinging)
    heldRinging.removeAll()
    for ring in held { onRinging(ring) }
  }

  private func deliverHeldAnswers() {
    guard let onAnswer else { return }
    let held = heldAnswers.filter { lifecycle.isPending($0.id) }
    heldAnswers.removeAll()
    for answer in held { onAnswer(answer.ring) }
  }

  private func deliverHeldDeclines() {
    guard let onDecline else { return }
    let held = heldDeclines
    heldDeclines.removeAll()
    for ring in held { onDecline(ring) }
  }
}

extension CallKitReporter: CallProviderEvents {
  public func providerStarted(video: Bool) {
    Self.activateAudio(video: video)
    publishCurrentRoute()
  }

  public func providerAnswered(_ id: UUID) {
    let plan = CallAudioPlan.forRing(isVoice: rings.ring(forCall: id)?.isVoice)
    Self.activateAudio(video: plan.video)
    publishCurrentRoute()
    guard let ring = rings.answer(id) else {
      provider.reportEnded(id, reason: .failed)
      return
    }
    lifecycle.answer(id, ring: ring)
    answerCount += 1
    expiries[id] = clock.after(Self.answerTimeout) { [weak self] in
      self?.abandonAnswer(id, as: .expired)
    }
    if let onAnswer {
      onAnswer(ring)
    } else {
      heldAnswers.append((id, ring))
    }
  }

  public func providerEnded(_ id: UUID) {
    if rings.consumeAcknowledgement(id) { return }
    if let ring = rings.decline(id) {
      if let onDecline {
        onDecline(ring)
      } else {
        heldDeclines.append(ring)
      }
      return
    }
    if rings.ring(forCall: id) != nil { return }
    if lifecycle.isPending(id) {
      abandonAnswer(id, as: .endedBySystem)
      return
    }
    if endingFromApp.remove(id) == nil {
      onEndedBySystem?(lifecycle.appId(for: id))
    }
  }

  public func providerMuted(_ muted: Bool) {
    onMicrophoneMuted?(muted)
  }
}

@MainActor
private final class RingAdapter: CallRingProviding {
  private let provider: any CallProviding

  init(provider: any CallProviding) {
    self.provider = provider
  }

  func reportIncoming(_ call: ReportedCall) async throws {
    try await provider.reportIncoming(
      call.id,
      update: CallProviderUpdate(
        handle: call.handle, title: call.callerName, hasVideo: call.hasVideo))
  }

  func end(_ id: UUID, reason: CallRingEnd) {
    provider.reportEnded(id, reason: reason)
  }
}
