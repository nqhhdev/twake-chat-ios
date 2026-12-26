import AVFoundation
import Domain
import Foundation

public enum CallAnswerEnd: Sendable, Equatable {
  case endedBySystem
  case failed
  case expired
}

@MainActor
public final class CallKitReporter: NSObject, CallSystemReporting, CallRecentsSettings {
  public static let answerTimeout: Duration = .seconds(30)
  public static let listsCallsInRecentsKey = "calls.listsInRecents"

  public var onEndedBySystem: (@MainActor (UUID) -> Void)?
  public var onMicrophoneMuted: (@MainActor (Bool) -> Void)?
  public var onOutputRoute: (@MainActor (CallOutputRoute) -> Void)?
  public var onAudioActivated: (@MainActor () -> Void)?
  public var onAnswer: (@MainActor (CallRing) -> Void)? {
    didSet { deliverHeldAnswers() }
  }
  public var onDecline: (@MainActor (CallRing) -> Void)? {
    didSet { deliverHeldDeclines() }
  }
  public var onRinging: (@MainActor (CallRing) -> Void)? {
    didSet { deliverHeldRinging() }
  }
  public var onRingShown: (@MainActor () -> Void)?
  public var onIncomingEnded: (@MainActor (CallRing, CallRingEnd?) -> Void)?
  public var onAnswerEnded: (@MainActor (CallRing, CallAnswerEnd) -> Void)?
  public var onStarted: (@MainActor (String, String, Bool) -> Void)?
  public var accountUserId: (@MainActor () -> String?)?
  public var onStoppedListingCalls: (@MainActor () -> Void)?
  public var listsCallsInRecents: Bool {
    didSet {
      defaults?.set(listsCallsInRecents, forKey: Self.listsCallsInRecentsKey)
      if oldValue, !listsCallsInRecents { onStoppedListingCalls?() }
      applyRecentsSetting()
    }
  }
  private let provider: any CallProviding
  private let clock: any Clock<Duration>
  private let audio: AudioSessionCoordinator
  private var preferredRoute: CallOutputRoute?
  private let rings: CallRingDispatcher
  private var endingFromApp: Set<UUID> = []
  private var lifecycle = IncomingCallLifecycle()
  private var expiries: [UUID: Task<Void, Never>] = [:]
  private var heldAnswers: [(id: UUID, ring: CallRing)] = []
  private var heldDeclines: [CallRing] = []
  private var heldRinging: [CallRing] = []
  private var answerSequence = 0
  private var standingAnswers: [UUID: Int] = [:]
  private var callId: UUID?
  private var routesAsVoice = false
  private var startedUpdate: CallProviderUpdate?
  private var heldMute = false
  private var appliedListsCallsInRecents = true
  private let defaults: UserDefaults?

  public var latestAnswer: Int { standingAnswers.values.max() ?? 0 }

  public init(
    provider: any CallProviding, audio: AudioSessionCoordinator,
    clock: any Clock<Duration> = ContinuousClock(), defaults: UserDefaults? = nil
  ) {
    self.defaults = defaults
    listsCallsInRecents =
      defaults?.object(forKey: Self.listsCallsInRecentsKey) as? Bool ?? true
    self.provider = provider
    self.audio = audio
    self.clock = clock
    let adapter = RingAdapter(provider: provider)
    rings = CallRingDispatcher(provider: adapter, clock: clock)
    super.init()
    adapter.handle = { [weak self] roomId, userId in
      self?.handle(roomId: roomId, userId: userId) ?? roomId
    }
    rings.onFinished = { [weak self] ring, reason in
      self?.onIncomingEnded?(ring, reason)
    }
    adapter.ended = { [weak self] in self?.applyRecentsSetting() }
    provider.events = self
    NotificationCenter.default.addObserver(
      self, selector: #selector(routeChanged), name: AVAudioSession.routeChangeNotification,
      object: AVAudioSession.sharedInstance())
    applyRecentsSetting()
  }

  private func handle(roomId: String, userId: String?) -> String {
    guard let userId = userId ?? accountUserId?(),
      let handle = CallHandle(userId: userId, roomId: roomId)
    else { return roomId }
    return handle.value
  }

  private func applyRecentsSetting() {
    guard listsCallsInRecents != appliedListsCallsInRecents, callId == nil,
      !lifecycle.isAwaitingJoin, rings.ringingRings.isEmpty
    else { return }
    appliedListsCallsInRecents = listsCallsInRecents
    provider.setListsCallsInRecents(listsCallsInRecents)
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
      onRingShown?()
      if let onRinging {
        onRinging(ring)
      } else {
        heldRinging.append(ring)
      }
    }
    return delivery
  }

  public var ringingRings: [CallRing] { rings.ringingRings }

  public var isAwaitingAnswer: Bool { lifecycle.isAwaitingJoin }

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

  public func endIncoming(eventId: String, as reason: CallRingEnd) {
    rings.end(eventId: eventId, reason: reason)
  }

  public func reportStarted(_ id: UUID, roomId: String, title: String, hasVideo: Bool) async {
    callId = id
    let update = CallProviderUpdate(
      handle: handle(roomId: roomId, userId: nil), title: title, hasVideo: hasVideo)
    startedUpdate = update
    onStarted?(roomId, title, hasVideo)
    if heldMute {
      heldMute = false
      onMicrophoneMuted?(true)
    }
    if let systemId = lifecycle.join(id, roomId: roomId) {
      cancelExpiry(systemId)
      return
    }
    try? await provider.requestStart(id, update: update)
    provider.reportUpdated(id, update: update)
    provider.reportStartedConnecting(id)
  }

  public func reportConnected(_ id: UUID) {
    guard !lifecycle.isAnswered(id) else { return }
    provider.reportConnected(id)
  }

  public func reportEnded(_ id: UUID) async {
    if callId == id {
      callId = nil
      startedUpdate = nil
    }
    heldMute = false
    let systemId = lifecycle.systemId(for: id)
    lifecycle.end(id)
    preferredRoute = nil
    endingFromApp.insert(systemId)
    do {
      try await provider.requestEnd(systemId)
    } catch {
      endingFromApp.remove(systemId)
      provider.reportEnded(systemId, reason: .remoteEnded)
    }
    releaseAudioIfIdle()
    applyRecentsSetting()
  }

  public func reportMicrophoneMuted(_ muted: Bool) {
    guard let callId else { return }
    let systemId = lifecycle.systemId(for: callId)
    let provider = provider
    Task { try? await provider.requestMuted(systemId, muted: muted) }
  }

  public func applyOutputRoute(_ route: CallOutputRoute) {
    preferredRoute = route
    audio.useRoute(route)
  }

  public func currentOutputRoute() -> CallOutputRoute {
    audio.outputRoute
  }

  public func reportCameraOn(_ id: UUID) {
    guard callId == id else { return }
    if let started = startedUpdate, !started.hasVideo {
      let video = CallProviderUpdate(handle: started.handle, title: started.title, hasVideo: true)
      startedUpdate = video
      provider.reportUpdated(lifecycle.systemId(for: id), update: video)
    }
    guard routesAsVoice, !lifecycle.isAwaitingJoin else { return }
    configureAudio(video: true)
    if let preferredRoute { audio.useRoute(preferredRoute) }
    publishCurrentRoute()
  }

  private func configureAudio(video: Bool) {
    routesAsVoice = !video
    audio.configureSystemCall(video: video)
  }

  private func releaseAudioIfIdle() {
    guard callId == nil, !lifecycle.isAwaitingJoin else { return }
    audio.releaseSystemCall()
  }

  private func abandonAnswer(_ id: UUID, as end: CallAnswerEnd) {
    guard let ring = lifecycle.abandon(id) else { return }
    heldMute = false
    cancelExpiry(id)
    standingAnswers[id] = nil
    if end != .endedBySystem { provider.reportEnded(id, reason: .failed) }
    releaseAudioIfIdle()
    onAnswerEnded?(ring, end)
    applyRecentsSetting()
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
    guard callId != nil else { return }
    configureAudio(video: video)
  }

  public func providerActivatedAudio() {
    audio.systemActivated()
    if let preferredRoute { audio.useRoute(preferredRoute) }
    publishCurrentRoute()
    onAudioActivated?()
  }

  public func providerDeactivatedAudio() {
    audio.systemDeactivated()
  }

  public func providerAnswered(_ id: UUID) {
    let plan = CallAudioPlan.forRing(isVoice: rings.ring(forCall: id)?.isVoice)
    guard let ring = rings.answer(id) else {
      if rings.ring(forCall: id) != nil { return }
      provider.reportEnded(id, reason: .failed)
      return
    }
    configureAudio(video: plan.video)
    lifecycle.answer(id, ring: ring)
    answerSequence += 1
    standingAnswers[id] = answerSequence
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
    defer { applyRecentsSetting() }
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

  public func providerReset() {
    let ended = callId
    callId = nil
    heldMute = false
    for expiry in expiries.values { expiry.cancel() }
    expiries.removeAll()
    let unjoined = lifecycle.reset()
    standingAnswers.removeAll()
    heldAnswers.removeAll()
    heldRinging.removeAll()
    endingFromApp.removeAll()
    preferredRoute = nil
    routesAsVoice = false
    startedUpdate = nil
    rings.reset()
    audio.systemDeactivated()
    audio.releaseSystemCall()
    for ring in unjoined { onAnswerEnded?(ring, .endedBySystem) }
    if let ended { onEndedBySystem?(ended) }
    applyRecentsSetting()
  }

  public func providerMuted(_ muted: Bool) {
    if callId == nil { heldMute = muted }
    onMicrophoneMuted?(muted)
  }
}

@MainActor
private final class RingAdapter: CallRingProviding {
  private let provider: any CallProviding
  var handle: (@MainActor (String, String?) -> String)?
  var ended: (@MainActor () -> Void)?

  init(provider: any CallProviding) {
    self.provider = provider
  }

  func reportIncoming(_ call: ReportedCall) async throws {
    try await provider.reportIncoming(
      call.id,
      update: CallProviderUpdate(
        handle: handle?(call.handle, call.accountUserId) ?? call.handle, title: call.callerName,
        hasVideo: call.hasVideo))
  }

  func end(_ id: UUID, reason: CallRingEnd) {
    provider.reportEnded(id, reason: reason)
    ended?()
  }
}
