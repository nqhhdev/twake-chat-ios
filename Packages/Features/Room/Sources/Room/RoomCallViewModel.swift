import AVFoundation
import Domain
import Foundation
import Observation

public enum CallOutputRoute: Equatable, Sendable {
  case earpiece
  case speaker
  case bluetooth

  public static func matching(portTypes: [String]) -> CallOutputRoute {
    if portTypes.contains(where: Self.isBluetooth) { return .bluetooth }
    if portTypes.contains(AVAudioSession.Port.builtInSpeaker.rawValue) { return .speaker }
    return .earpiece
  }

  private static func isBluetooth(_ portType: String) -> Bool {
    portType == AVAudioSession.Port.bluetoothHFP.rawValue
      || portType == AVAudioSession.Port.bluetoothA2DP.rawValue
      || portType == AVAudioSession.Port.bluetoothLE.rawValue
  }
}

struct CallAudioPlan: Equatable, Sendable {
  let video: Bool

  var usesSpeaker: Bool { video }

  static func forRing(isVoice: Bool?) -> CallAudioPlan {
    CallAudioPlan(video: isVoice != true)
  }
}

@MainActor
public protocol CallSystemReporting: AnyObject {
  var onEndedBySystem: (@MainActor (UUID) -> Void)? { get set }
  var onMicrophoneMuted: (@MainActor (Bool) -> Void)? { get set }
  var onOutputRoute: (@MainActor (CallOutputRoute) -> Void)? { get set }
  var onAudioActivated: (@MainActor () -> Void)? { get set }
  var onRingShown: (@MainActor () -> Void)? { get set }
  var ringingRings: [CallRing] { get }
  func reportStarted(_ id: UUID, roomId: String, title: String, hasVideo: Bool) async
  func reportCameraOn(_ id: UUID)
  func reportConnected(_ id: UUID)
  func reportEnded(_ id: UUID) async
  func endIncoming(roomId: String)
  func endIncoming(eventId: String, as reason: CallRingEnd)
  func reportMicrophoneMuted(_ muted: Bool)
  func applyOutputRoute(_ route: CallOutputRoute)
  func currentOutputRoute() -> CallOutputRoute
  var latestAnswer: Int { get }
  func pendingAnswer(roomId: String) -> UUID?
  func answerFailed(_ id: UUID)
}

extension CallSystemReporting {
  public func endIncoming(roomId: String) {}
  public func endIncoming(eventId: String, as reason: CallRingEnd) {}
  public func reportMicrophoneMuted(_ muted: Bool) {}
  public func reportCameraOn(_ id: UUID) {}
  public func applyOutputRoute(_ route: CallOutputRoute) {}
  public func currentOutputRoute() -> CallOutputRoute { .speaker }
  public var latestAnswer: Int { 0 }
  public var onAudioActivated: (@MainActor () -> Void)? {
    get { nil }
    set {}
  }
  public func pendingAnswer(roomId: String) -> UUID? { nil }
  public func answerFailed(_ id: UUID) {}
  public var onRingShown: (@MainActor () -> Void)? {
    get { nil }
    set {}
  }
  public var ringingRings: [CallRing] { [] }
}

enum CallWidgetAction {
  static let hangUpActions: Set<String> = ["im.vector.hangup", "io.element.close"]

  static func isHangUp(_ message: String) -> Bool {
    guard let object = parse(message), object["api"] as? String == "fromWidget",
      let action = object["action"] as? String
    else { return false }
    return hangUpActions.contains(action)
  }

  static func isJoined(_ message: String) -> Bool {
    guard let object = parse(message), object["api"] as? String == "fromWidget" else {
      return false
    }
    return object["action"] as? String == "io.element.join"
  }

  static func hangUp(widgetId: String?) -> String {
    toWidget("im.vector.hangup", widgetId: widgetId, data: [:])
  }

  static func deviceMute(
    audioEnabled: Bool, widgetId: String?, requestId: String = UUID().uuidString
  ) -> String {
    toWidget(
      "io.element.device_mute", widgetId: widgetId, requestId: requestId,
      data: ["audio_enabled": audioEnabled])
  }

  static func cameraOff(widgetId: String?) -> String {
    toWidget("io.element.device_mute", widgetId: widgetId, data: ["video_enabled": false])
  }

  private static func toWidget(
    _ action: String, widgetId: String?, requestId: String = UUID().uuidString,
    data: [String: Any]
  ) -> String {
    var object: [String: Any] = [
      "api": "toWidget", "action": action, "requestId": requestId, "data": data,
    ]
    object["widgetId"] = widgetId
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
      let text = String(data: data, encoding: .utf8)
    else { return "" }
    return text
  }

  static func audioEnabled(_ message: String, api: String) -> Bool? {
    deviceState("audio_enabled", in: message, api: api)
  }

  static func videoEnabled(_ message: String, api: String) -> Bool? {
    deviceState("video_enabled", in: message, api: api)
  }

  private static func deviceState(_ key: String, in message: String, api: String) -> Bool? {
    guard let object = parse(message), object["api"] as? String == api, object["response"] == nil,
      object["action"] as? String == "io.element.device_mute",
      let data = object["data"] as? [String: Any]
    else { return nil }
    return data[key] as? Bool
  }

  static func muteAnswer(_ message: String) -> (requestId: String, isMuted: Bool)? {
    guard let object = parse(message), object["api"] as? String == "toWidget",
      object["action"] as? String == "io.element.device_mute",
      let requestId = object["requestId"] as? String,
      let response = object["response"] as? [String: Any]
    else { return nil }
    return (requestId, response["audio_enabled"] as? Bool == false)
  }

  private static func parse(_ message: String) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: Data(message.utf8))) as? [String: Any]
  }
}

struct VoiceCameraGate {
  enum Reaction: Equatable {
    case turnOff
    case follow
    case ignore
  }

  private enum State {
    case armed
    case turningOff
    case open
  }

  private var state: State

  init(isVoice: Bool) {
    state = isVoice ? .armed : .open
  }

  mutating func joined() -> Reaction {
    let isUnconfirmed = state == .turningOff
    state = .open
    return isUnconfirmed ? .turnOff : .ignore
  }

  mutating func camera(enabled: Bool) -> Reaction {
    switch (state, enabled) {
    case (.armed, true), (.turningOff, true):
      state = .turningOff
      return .turnOff
    case (.turningOff, false):
      state = .open
      return .ignore
    case (.open, true): return .follow
    default: return .ignore
    }
  }
}

@MainActor @Observable
public final class ActiveCall: Identifiable {
  public let id = UUID()
  public let title: String
  public private(set) var hasEnded = false
  public private(set) var isDeclined = false
  @ObservationIgnored let session: any CallWidgetSession
  let meetBase: URL?
  private(set) var participantCount = 0
  var microphoneCapture = MeetMicrophone.Capture.none
  @ObservationIgnored private let states: (@Sendable () async -> AsyncStream<RoomCallState>)?

  init(
    session: any CallWidgetSession, title: String, meetBase: URL? = nil,
    states: (@Sendable () async -> AsyncStream<RoomCallState>)? = nil
  ) {
    self.states = states
    self.session = session
    self.title = title
    self.meetBase = meetBase
  }

  public var url: URL { session.url }

  @ObservationIgnored private(set) var postedToWidget: [String] = []
  @ObservationIgnored var deliverToWidget: (@MainActor (String) -> Void)?

  @ObservationIgnored var releaseMedia: (@MainActor () -> Void)?

  func postToWidget(_ message: String) {
    postedToWidget.append(message)
    deliverToWidget?(message)
  }

  func fromWidget(_ message: String) async -> Bool {
    await session.receiveFromWidget(message)
    if CallWidgetAction.isHangUp(message) {
      hasEnded = true
    }
    return CallWidgetAction.isJoined(message)
  }

  func watchPeople() async {
    guard let states else { return }
    for await state in await states() {
      participantCount = state.people.count
    }
  }

  func markEnded() {
    hasEnded = true
    releaseMedia?()
    releaseMedia = nil
  }

  func markDeclined() { isDeclined = true }
}

enum CallHeaderButton: Equatable {
  case join
  case voice
  case video
}

struct CallRequest: Equatable {
  let title: String
  let joining: Bool
  var isVoice: Bool?

  func skipLobby(answeredBySystem: Bool, joinsRunningCall: Bool = false) -> Bool? {
    if isVoice == nil && (joining || joinsRunningCall) { return false }
    return answeredBySystem && isVoice != true ? true : nil
  }
}

@MainActor @Observable
public final class RoomCallViewModel {
  public let roomId: String
  public private(set) var isAvailable = false {
    didSet { if isAvailable, !oldValue { loadFaces(faceIds) } }
  }
  public private(set) var state = RoomCallState.idle
  public private(set) var isOpening = false
  private var loadedFaces: [CallParticipant] = []
  private var window: RunningCallWindow?
  private var earliestStart: Date?
  private var sawNoCall = false
  private var isExpired = false
  @ObservationIgnored private var windowWatch: Task<Void, Never>?
  @ObservationIgnored private var faceLoad: (ids: [String], task: Task<Void, Never>)?
  @ObservationIgnored private var availabilityCheck: Task<Void, Never>?
  public var errorMessage: String?
  private(set) var replaceCallPrompt: String?

  @ObservationIgnored private let repository: any RoomCallRepository
  @ObservationIgnored private let answerRetry: Duration
  @ObservationIgnored private let system: (any CallSystemReporting)?
  @ObservationIgnored let center: CallCenter
  @ObservationIgnored private var pendingReplace: CallRequest?
  @ObservationIgnored private var queuedJoin: CallRequest?
  @ObservationIgnored var colorScheme = CallColorScheme.dark
  @ObservationIgnored var textSize = CallTextSize.large

  public init(
    roomId: String, repository: any RoomCallRepository,
    system: (any CallSystemReporting)? = nil, center: CallCenter,
    answerRetry: Duration = .seconds(5)
  ) {
    self.answerRetry = answerRetry
    self.roomId = roomId
    self.repository = repository
    self.system = system
    self.center = center
  }

  public var activeCall: ActiveCall? {
    center.isInCall(roomId: roomId) ? center.call : nil
  }

  public var participantCount: Int { state.people.count }

  static let shownFaces = 3

  public var isLive: Bool {
    RoomCallState.isLive(
      hasRoomCall: state.isActive && !isExpired, isOwnCall: activeCall != nil)
  }

  func isLive(ringSentAt: Date, newestRingAt: Date? = nil) -> Bool {
    guard isLive, newestRingAt.map({ ringSentAt >= $0 }) ?? true else { return false }
    if let earliestStart,
      RunningCallWindow.includesRing(sentAt: ringSentAt, startedAt: earliestStart)
    {
      return true
    }
    return !sawNoCall
      && RunningCallWindow.isWithinLongestLife(ringSentAt: ringSentAt, now: Date())
  }

  var canJoinFromTimeline: Bool {
    isAvailable && isLive && center.call == nil
  }

  private var faceIds: [String] { Array(state.people.prefix(Self.shownFaces)) }

  var faces: [CallParticipant] {
    loadedFaces.map(\.id) == faceIds ? loadedFaces : []
  }

  var hiddenCount: Int { max(0, participantCount - faces.count) }

  var bannerAction: String {
    activeCall == nil ? localized("Join") : localized("Return to call")
  }

  var bannerLabel: String {
    "\(bannerSentence). \(bannerAction)"
  }

  private var bannerSentence: String {
    let names = faces.prefix(2).map(\.name)
    let others = participantCount - names.count
    switch (names.count, others) {
    case (1, 0): return localized("Call in progress with \(names[0])")
    case (2, 0): return localized("Call in progress with \(names[0]) and \(names[1])")
    case (2, 1...):
      let rest = localized("\(others) others")
      return localized("Call in progress with \(names[0]), \(names[1]) and \(rest)")
    default:
      guard participantCount > 0 else { return localized("Call in progress") }
      let people = localized("\(participantCount) people")
      return localized("Call in progress, \(people)")
    }
  }

  public var microphoneMuted: Bool { center.microphoneMuted }

  public var outputRoute: CallOutputRoute { center.outputRoute }

  public var actionTitle: String {
    state.isActive ? localized("Join call") : localized("Video call")
  }

  func headerButtons(isDirect: Bool) -> [CallHeaderButton] {
    guard isAvailable else { return [] }
    if state.isActive { return [.join] }
    return isDirect ? [.voice, .video] : [.video]
  }

  public func load() async {
    isAvailable = await repository.isAvailable()
  }

  public func joinIfAnswered(title: String) async {
    guard center.pendingJoinRoomId == roomId else { return }
    if !isAvailable { await load() }
    let isCallBack = center.isCallBack(roomId: roomId)
    let isVoice = center.answeredKind(roomId: roomId)
    guard isAvailable, center.takePendingJoin(roomId: roomId) else { return }
    await open(title: title, joining: !isCallBack, isVoice: isVoice)
  }

  func joinWhenAvailable(title: String) async {
    await joinIfAnswered(title: title)
    while center.pendingJoinRoomId == roomId {
      do { try await Task.sleep(for: answerRetry) } catch { return }
      await joinIfAnswered(title: title)
    }
  }

  public func watch() async {
    var wasActive = false
    earliestStart = nil
    sawNoCall = false
    for await next in await repository.callStates(roomId: roomId) {
      state = next
      if wasActive && !next.isActive { system?.endIncoming(roomId: roomId) }
      wasActive = next.isActive
      if next.isActive { checkAvailability() }
      watchWindow(isActive: next.isActive)
      loadFaces(isAvailable ? faceIds : [])
    }
  }

  private func watchWindow(isActive: Bool) {
    windowWatch?.cancel()
    guard isActive else {
      sawNoCall = true
      earliestStart = nil
      window = nil
      isExpired = false
      return
    }
    windowWatch = Task { [weak self, repository, roomId] in
      while !Task.isCancelled {
        let next = await repository.runningCallWindow(roomId: roomId)
        guard !Task.isCancelled else { return }
        let isExpired = next?.isExpired(at: Date()) == true
        self?.window = next
        self?.isExpired = isExpired
        guard let next, !isExpired else { return }
        self?.noteStart(next.startedAt)
        do {
          try await Task.sleep(for: .seconds(next.expiresAt.timeIntervalSinceNow))
        } catch { return }
      }
    }
  }

  private func noteStart(_ date: Date) {
    earliestStart = min(earliestStart ?? date, date)
  }

  private func checkAvailability() {
    guard !isAvailable, availabilityCheck == nil else { return }
    availabilityCheck = Task { [weak self, repository] in
      let available = await repository.passiveAvailability() == .available
      if available { self?.isAvailable = true }
      self?.availabilityCheck = nil
    }
  }

  private func loadFaces(_ ids: [String]) {
    guard ids != faceLoad?.ids else { return }
    faceLoad?.task.cancel()
    faceLoad = nil
    if ids.isEmpty {
      loadedFaces = []
      return
    }
    guard ids != loadedFaces.map(\.id) || !loadedFaces.allSatisfy(\.isResolved) else { return }
    let task = Task { [weak self, repository, roomId] in
      let loaded = await repository.participants(roomId: roomId, userIds: ids)
      guard !Task.isCancelled else { return }
      self?.loadedFaces = loaded
      self?.faceLoad = nil
    }
    faceLoad = (ids, task)
  }

  public func open(title: String, joining: Bool = false, isVoice: Bool? = nil) async {
    let request = CallRequest(title: title, joining: joining, isVoice: isVoice)
    let answer = joining ? system?.pendingAnswer(roomId: roomId) : nil
    if activeCall != nil, answer == nil {
      center.restore()
      return
    }
    guard isAvailable else { return }
    if isOpening {
      if answer != nil { queuedJoin = request }
      return
    }
    if center.call != nil, answer == nil {
      pendingReplace = request
      center.minimize()
      replaceCallPrompt = localized("End the current call?")
      return
    }
    await openNow(request, answer: answer)
  }

  func takeReplace() -> CallRequest? {
    guard let pendingReplace else { return nil }
    let pending = pendingReplace
    self.pendingReplace = nil
    replaceCallPrompt = nil
    return pending
  }

  func confirmReplace() async {
    guard let pending = takeReplace() else { return }
    await completeReplace(pending)
  }

  func completeReplace(_ pending: CallRequest) async {
    await openNow(pending, answer: nil)
  }

  func cancelReplace() {
    pendingReplace = nil
    replaceCallPrompt = nil
  }

  private func openNow(_ request: CallRequest, answer: UUID?) async {
    guard isAvailable, !isOpening else { return }
    isOpening = true
    await attemptOpen(request, answer: answer)
    isOpening = false
    guard let queued = queuedJoin else { return }
    queuedJoin = nil
    if let next = system?.pendingAnswer(roomId: roomId) {
      await openNow(queued, answer: next)
    }
  }

  private func attemptOpen(_ request: CallRequest, answer: UUID?) async {
    var request = request
    let joining = request.joining
    let intent: CallIntent = joining || state.isActive ? .join : .start
    let joinsRunningCall = !joining && intent == .join
    errorMessage = nil
    let latestAnswer = system?.latestAnswer
    if joinsRunningCall, request.isVoice == nil {
      request.isVoice = await repository.runningCallIsVoice(roomId: roomId)
    }
    do {
      let session = try await repository.open(
        roomId: roomId, intent: intent,
        presentation: CallPresentation(
          colorScheme: colorScheme, fontScale: textSize.fontScale,
          skipLobby: request.skipLobby(
            answeredBySystem: answer != nil, joinsRunningCall: joinsRunningCall),
          isVoice: request.isVoice == true))
      let repository = repository
      let roomId = roomId
      let call = ActiveCall(
        session: session, title: request.title,
        states: { await repository.callStates(roomId: roomId) })
      await center.start(
        call, roomId: roomId, system: system,
        outcome: joining ? .incoming : .outgoing, hasVideo: request.isVoice != true,
        answering: answer, latestAnswer: latestAnswer)
    } catch RoomCallError.notAllowed {
      failAnswer(answer)
      errorMessage = localized("You may not join a call in this chat.")
    } catch RoomCallError.notEncrypted {
      failAnswer(answer)
      errorMessage = localized(
        "This chat is not encrypted yet, so nothing was sent. Turn on encryption in the chat info, or leave the chat."
      )
    } catch RoomCallError.notJoined {
      failAnswer(answer)
      errorMessage = localized("You are no longer in this chat.")
    } catch {
      failAnswer(answer)
      errorMessage = localized("The call could not be started. Please try again.")
    }
  }

  private func failAnswer(_ answer: UUID?) {
    if let answer { system?.answerFailed(answer) }
  }

  public func fromWidget(_ message: String) async {
    guard let id = activeCall?.id else { return }
    await center.fromWidget(message, callId: id)
  }

  public func setMicrophoneMuted(_ muted: Bool) {
    center.setMicrophoneMuted(muted)
  }

  public func setOutputRoute(_ route: CallOutputRoute) {
    center.setOutputRoute(route)
  }

  public func close() async {
    guard activeCall != nil else { return }
    await center.end()
  }
}
