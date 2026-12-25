import Domain
import Foundation
import Observation

private struct PendingJoin: Equatable {
  let roomId: String
  let isCallBack: Bool
  var isVoice: Bool?
}

@MainActor @Observable
public final class CallCenter {
  public private(set) var call: ActiveCall?
  public private(set) var roomId: String?
  public private(set) var isMinimized = false
  public private(set) var microphoneMuted = false {
    didSet { if !microphoneMuted { isMuteAnnounced = false } }
  }
  @ObservationIgnored private var isMuteAnnounced = false
  public private(set) var outputRoute = CallOutputRoute.speaker
  private var pendingJoin: PendingJoin?
  public var pendingJoinRoomId: String? {
    get { pendingJoin?.roomId }
    set { pendingJoin = newValue.map { PendingJoin(roomId: $0, isCallBack: false) } }
  }
  @ObservationIgnored public var onCallEnded: (@MainActor () -> Void)?
  @ObservationIgnored let windowHost = CallWindowHost()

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
  @ObservationIgnored private var camera = VoiceCameraGate(isVoice: false)
  @ObservationIgnored private var connected = false
  @ObservationIgnored private var incomingRings: [String: IncomingRingWatch] = [:]
  @ObservationIgnored private let clock: any Clock<Duration>
  @ObservationIgnored private(set) var peerWatch: Task<Void, Never>?
  @ObservationIgnored private(set) var declineNotice: Task<Void, Never>?
  @ObservationIgnored private(set) var systemEnd: Task<Void, Never>?

  @ObservationIgnored private var heldMute = false
  @ObservationIgnored private var muteWish: Bool?
  @ObservationIgnored private(set) var muteCheck: (requestId: String, timeout: Task<Void, Never>)?

  public static let declinedNoticeTime: Duration = .seconds(2)
  public static let muteAnswerTime: Duration = .seconds(5)

  public init(
    audio: AudioSessionCoordinator, system: (any CallSystemReporting)? = nil,
    history: (any CallHistoryStoring)? = nil, now: @escaping @Sendable () -> Date = { Date() },
    clock: any Clock<Duration> = ContinuousClock()
  ) {
    self.clock = clock
    self.audio = audio
    voicePlayer = VoiceMessagePlayer(audio: audio)
    callSystem = system
    self.history = history
    self.now = now
    voicePlayer.isRinging = { [weak self] in self?.callSystem?.ringingRings.isEmpty == false }
    callSystem?.onRingShown = { [weak self] in self?.voicePlayer.pause() }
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
    ring: CallRing, watch: IncomingRingWatch, system: any CallSystemReporting
  ) async {
    incomingRings[ring.eventId] = watch
    defer {
      incomingRings[ring.eventId] = nil
      watch.cancel()
    }
    var sawCall = false
    for await signal in watch.signals {
      guard incomingRings[ring.eventId] != nil else { return }
      let step = IncomingRingStop.apply(sawCall: sawCall, signal: signal)
      sawCall = step.sawCall
      if let reason = step.end {
        system.endIncoming(eventId: ring.eventId, as: reason)
        return
      }
    }
  }

  public func ringEnded(_ ring: CallRing, as reason: CallRingEnd?) {
    incomingRings.removeValue(forKey: ring.eventId)?.cancel()
    if reason == .remoteEnded || reason == .unanswered {
      noteRing(ring, outcome: .missed)
    }
  }

  public func stopIncomingRings() {
    let watches = incomingRings
    incomingRings.removeAll()
    for watch in watches.values { watch.cancel() }
  }

  public func requestAnswer(roomId: String, isVoice: Bool?) {
    pendingJoin = PendingJoin(roomId: roomId, isCallBack: false, isVoice: isVoice)
  }

  public func answeredKind(roomId: String) -> Bool? {
    pendingJoin?.roomId == roomId ? pendingJoin?.isVoice : nil
  }

  public func requestCallBack(roomId: String, isVoice: Bool? = nil) {
    pendingJoin = PendingJoin(roomId: roomId, isCallBack: true, isVoice: isVoice)
  }

  public func isCallBack(roomId: String) -> Bool {
    pendingJoin?.roomId == roomId && pendingJoin?.isCallBack == true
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
      if camera.joined() == .turnOff {
        call.postToWidget(CallWidgetAction.cameraOff(widgetId: call.session.widgetId))
      }
      connect(call)
    }
    if let answer = CallWidgetAction.muteAnswer(message), answer.requestId == muteCheck?.requestId {
      if answer.isMuted { forgetMuteCheck() } else { muteFailed(answer.requestId) }
    }
    if let enabled = CallWidgetAction.audioEnabled(message, api: "fromWidget") {
      noteWidgetMicrophone(muted: !enabled)
    }
    if let enabled = CallWidgetAction.videoEnabled(message, api: "fromWidget") {
      switch camera.camera(enabled: enabled) {
      case .turnOff:
        call.postToWidget(CallWidgetAction.cameraOff(widgetId: call.session.widgetId))
      case .follow: system?.reportCameraOn(callId)
      case .ignore: break
      }
    }
    guard call.hasEnded, !call.isDeclined else { return }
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
    muteWish = muted
    heldMute = muted && !connected
    sendMicrophoneState(to: call)
  }

  private func connect(_ call: ActiveCall) {
    connected = true
    heldMute = false
    if muteWish == true { restateMicrophone(to: call) }
    system?.reportConnected(call.id)
  }

  private func noteWidgetMicrophone(muted: Bool) {
    if heldMute, !muted { return }
    heldMute = false
    forgetMuteCheck()
    guard microphoneMuted != muted else { return }
    microphoneMuted = muted
    muteWish = muted
    system?.reportMicrophoneMuted(muted)
  }

  private func restateMicrophone(to call: ActiveCall) {
    if let muteWish, muteWish != microphoneMuted {
      microphoneMuted = muteWish
      system?.reportMicrophoneMuted(muteWish)
    }
    sendMicrophoneState(to: call)
  }

  private func sendMicrophoneState(to call: ActiveCall) {
    forgetMuteCheck()
    let requestId = UUID().uuidString
    let widgetId = call.session.widgetId
    if connected, microphoneMuted, widgetId != nil {
      let timeout = clock.after(Self.muteAnswerTime) { [weak self] in
        self?.muteFailed(requestId)
      }
      muteCheck = (requestId, timeout)
    }
    call.postToWidget(
      CallWidgetAction.deviceMute(
        audioEnabled: !microphoneMuted, widgetId: widgetId, requestId: requestId))
  }

  private func muteFailed(_ requestId: String) {
    guard muteCheck?.requestId == requestId else { return }
    forgetMuteCheck()
    microphoneMuted = false
    system?.reportMicrophoneMuted(false)
  }

  private func forgetMuteCheck() {
    muteCheck?.timeout.cancel()
    muteCheck = nil
  }

  var showsMutedMicrophone: Bool {
    guard let call else { return false }
    return MeetMicrophone.showsMuted(
      isMeetCall: call.meetBase != nil, isMutedBySystem: microphoneMuted,
      capture: call.microphoneCapture)
  }

  func unmuteMicrophone() {
    guard showsMutedMicrophone else { return }
    guard let system else { return setMicrophoneMuted(false) }
    system.reportMicrophoneMuted(false)
  }

  func takeMuteAnnouncement() -> Bool {
    guard showsMutedMicrophone, !isMuteAnnounced else { return false }
    isMuteAnnounced = true
    return true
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
    camera = VoiceCameraGate(isVoice: !hasVideo)
    connected = false
    heldMute = false
    muteWish = nil
    startedAt = now()
    microphoneMuted = false
    isMinimized = false
    bind(system)
    outputRoute = system?.currentOutputRoute() ?? .speaker
    let id = call.id
    watchPeer(of: call)
    await system?.reportStarted(id, roomId: roomId, title: call.title, hasVideo: hasVideo)
    if self.call?.id == id {
      outputRoute = system?.currentOutputRoute() ?? outputRoute
    }
    if self.call?.id != id {
      await call.session.end()
    }
  }

  func pageLoaded(callId: UUID) {
    guard let call, call.id == callId, !connected else { return }
    connect(call)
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
    peerWatch?.cancel()
    peerWatch = nil
    forgetMuteCheck()
    heldMute = false
    muteWish = nil
    declineNotice?.cancel()
    declineNotice = nil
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
    onCallEnded?()
    if let history, let room, let started {
      history.remember(
        CallHistoryRecord(
          id: id, roomId: room, title: title, startedAt: started, endedAt: endedAt,
          outcome: storedOutcome, hasVideo: video))
    }
  }

  private func watchPeer(of call: ActiveCall) {
    let session = call.session
    let id = call.id
    peerWatch = Task { [weak self] in
      for await _ in await session.peerDecline() {
        self?.peerDeclined(id)
        return
      }
    }
  }

  private func peerDeclined(_ id: UUID) {
    guard let call, call.id == id, !call.isDeclined else { return }
    call.markDeclined()
    call.postToWidget(CallWidgetAction.hangUp(widgetId: call.session.widgetId))
    declineNotice = clock.after(Self.declinedNoticeTime) { [weak self] in
      self?.endFromSystem(id)
    }
  }

  private func endFromSystem(_ id: UUID) {
    systemEnd = Task { await self.endIfCurrent(id) }
  }

  private func resumeCallMedia() {
    guard let call, muteWish != nil || call.session.widgetId == nil else { return }
    restateMicrophone(to: call)
  }

  private func bind(_ system: (any CallSystemReporting)?) {
    system?.onEndedBySystem = { [weak self] endedId in
      self?.endFromSystem(endedId)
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
