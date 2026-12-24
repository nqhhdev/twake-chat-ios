import Domain
import Foundation
import Observation

@MainActor @Observable
public final class CallCenter {
  public private(set) var call: ActiveCall?
  public private(set) var roomId: String?
  public private(set) var isMinimized = false
  public private(set) var microphoneMuted = false
  public private(set) var outputRoute = CallOutputRoute.speaker
  public var pendingJoinRoomId: String?

  @ObservationIgnored public let callSystem: (any CallSystemReporting)?
  @ObservationIgnored public let audio: AudioSessionCoordinator
  @ObservationIgnored public let voicePlayer: VoiceMessagePlayer
  @ObservationIgnored private var system: (any CallSystemReporting)?
  @ObservationIgnored private var transitioning = false
  @ObservationIgnored private var waiters: [CheckedContinuation<Void, Never>] = []
  @ObservationIgnored private let history: (any CallHistoryStoring)?
  @ObservationIgnored private let now: @Sendable () -> Date
  @ObservationIgnored private var startedAt: Date?
  @ObservationIgnored private var outcome = CallHistoryOutcome.outgoing
  @ObservationIgnored private var hasVideo = true
  @ObservationIgnored private var connected = false
  @ObservationIgnored private var incomingRings: [String: IncomingRingWatch] = [:]

  public init(
    audio: AudioSessionCoordinator, system: (any CallSystemReporting)? = nil,
    history: (any CallHistoryStoring)? = nil, now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.audio = audio
    voicePlayer = VoiceMessagePlayer(audio: audio)
    callSystem = system
    self.history = history
    self.now = now
  }

  public func isInCall(roomId: String) -> Bool {
    call != nil && self.roomId == roomId
  }

  func start(
    _ call: ActiveCall, roomId: String, system: (any CallSystemReporting)?,
    outcome: CallHistoryOutcome = .outgoing, hasVideo: Bool = true, answering: UUID? = nil,
    latestAnswer: Int? = nil
  ) async {
    await serialized {
      await self.begin(
        call, roomId: roomId, system: system, outcome: outcome, hasVideo: hasVideo,
        answering: answering, latestAnswer: latestAnswer)
    }
  }

  public func recentCalls() -> [CallHistoryRecord] {
    history?.records() ?? []
  }

  public func noteRing(_ ring: CallRing, outcome: CallHistoryOutcome, at date: Date? = nil) {
    let recordedAt = date ?? now()
    guard outcome == .missed || outcome == .declined else { return }
    history?.remember(
      CallHistoryRecord(
        id: UUID(), roomId: ring.roomId, title: ring.roomName, startedAt: recordedAt,
        endedAt: recordedAt, outcome: outcome, hasVideo: !ring.isVoice, eventId: ring.eventId))
  }

  public func followIncomingRing(
    roomId: String, watch: IncomingRingWatch, system: any CallSystemReporting
  ) async {
    incomingRings[roomId] = watch
    defer {
      incomingRings[roomId] = nil
      watch.cancel()
    }
    var sawCall = false
    for await signal in watch.signals {
      let step = IncomingRingStop.apply(sawCall: sawCall, signal: signal)
      sawCall = step.sawCall
      if step.end {
        system.endIncoming(roomId: roomId)
        return
      }
    }
  }

  public func stopIncomingRing(roomId: String) {
    incomingRings[roomId]?.cancel()
  }

  public func stopIncomingRings() {
    let watches = incomingRings
    incomingRings.removeAll()
    for watch in watches.values { watch.cancel() }
  }

  public func takePendingJoin(roomId: String) -> Bool {
    guard pendingJoinRoomId == roomId else { return false }
    pendingJoinRoomId = nil
    return true
  }

  public func minimize() {
    guard call != nil else { return }
    isMinimized = true
  }

  public func restore() {
    isMinimized = false
  }

  public func fromWidget(_ message: String, callId: UUID) async {
    guard let call, call.id == callId else { return }
    let joined = await call.fromWidget(message)
    guard self.call?.id == callId else { return }
    if joined {
      connected = true
      system?.reportConnected(callId)
    }
    if let enabled = CallWidgetAction.audioEnabled(message, api: "fromWidget") {
      let muted = !enabled
      if microphoneMuted != muted {
        microphoneMuted = muted
        system?.reportMicrophoneMuted(muted)
      }
    }
    guard call.hasEnded else { return }
    await serialized {
      guard self.call?.id == callId else { return }
      await self.endCurrent()
    }
  }

  public func end() async {
    await serialized { await self.endCurrent() }
  }

  func setMicrophoneMuted(_ muted: Bool) {
    guard let call, microphoneMuted != muted else { return }
    microphoneMuted = muted
    call.postToWidget(CallWidgetAction.deviceMute(audioEnabled: !muted))
  }

  func setOutputRoute(_ route: CallOutputRoute) {
    guard call != nil, outputRoute != route else { return }
    outputRoute = route
    system?.applyOutputRoute(route)
  }

  func noteOutputRoute(_ route: CallOutputRoute) {
    guard call != nil, outputRoute != route else { return }
    outputRoute = route
  }

  private func begin(
    _ call: ActiveCall, roomId: String, system: (any CallSystemReporting)?,
    outcome: CallHistoryOutcome, hasVideo: Bool, answering: UUID?, latestAnswer: Int?
  ) async {
    func isOvertaken() -> Bool {
      if let latestAnswer, let system, system.latestAnswer > latestAnswer { return true }
      if let answering { return system?.pendingAnswer(roomId: roomId) != answering }
      return false
    }
    func abandon() async {
      await call.session.end()
      if let answering { system?.answerFailed(answering) }
    }
    if isOvertaken() { return await abandon() }
    await endCurrent()
    if isOvertaken() { return await abandon() }
    audio.holdCall()
    self.call = call
    self.roomId = roomId
    self.system = system
    self.outcome = outcome
    self.hasVideo = hasVideo
    connected = false
    startedAt = now()
    microphoneMuted = false
    isMinimized = false
    bind(system)
    outputRoute = system?.currentOutputRoute() ?? .speaker
    let id = call.id
    await system?.reportStarted(id, roomId: roomId, title: call.title)
    if self.call?.id == id {
      outputRoute = system?.currentOutputRoute() ?? outputRoute
    }
    if self.call?.id != id {
      await call.session.end()
    }
  }

  func pageLoaded(callId: UUID) {
    guard call?.id == callId, !connected else { return }
    connected = true
    system?.reportConnected(callId)
  }

  func endIfCurrent(_ callId: UUID) async {
    await serialized {
      guard self.call?.id == callId else { return }
      await self.endCurrent()
    }
  }

  private func endCurrent() async {
    guard let call else { return }
    let system = self.system
    let id = call.id
    let room = roomId
    let title = call.title
    let started = startedAt
    let storedOutcome: CallHistoryOutcome =
      outcome == .incoming && !connected ? .missed : outcome
    let video = hasVideo
    let endedAt = now()
    unbind(system)
    self.call = nil
    roomId = nil
    self.system = nil
    microphoneMuted = false
    outputRoute = .speaker
    isMinimized = false
    startedAt = nil
    connected = false
    call.markEnded()
    await call.session.end()
    await system?.reportEnded(id)
    audio.releaseCall()
    if let history, let room, let started {
      history.remember(
        CallHistoryRecord(
          id: id, roomId: room, title: title, startedAt: started, endedAt: endedAt,
          outcome: storedOutcome, hasVideo: video))
    }
  }

  private func resumeCallMedia() {
    call?.postToWidget(CallWidgetAction.deviceMute(audioEnabled: !microphoneMuted))
  }

  private func bind(_ system: (any CallSystemReporting)?) {
    system?.onEndedBySystem = { [weak self] endedId in
      guard let self else { return }
      Task { await self.endIfCurrent(endedId) }
    }
    system?.onMicrophoneMuted = { [weak self] muted in
      self?.setMicrophoneMuted(muted)
    }
    system?.onOutputRoute = { [weak self] route in
      self?.noteOutputRoute(route)
    }
    system?.onAudioActivated = { [weak self] in
      self?.resumeCallMedia()
    }
  }

  private func unbind(_ system: (any CallSystemReporting)?) {
    system?.onEndedBySystem = nil
    system?.onMicrophoneMuted = nil
    system?.onOutputRoute = nil
    system?.onAudioActivated = nil
  }

  private func serialized(_ body: () async -> Void) async {
    if transitioning {
      await withCheckedContinuation { waiters.append($0) }
    } else {
      transitioning = true
    }
    await body()
    if waiters.isEmpty {
      transitioning = false
    } else {
      waiters.removeFirst().resume()
    }
  }
}
