import AVFoundation
import CallKit
import Domain
import Foundation

@MainActor
public final class CallKitReporter: NSObject, CallSystemReporting {
  public static let shared = CallKitReporter()

  public var onEndedBySystem: (@MainActor (UUID) -> Void)?
  public var onMicrophoneMuted: (@MainActor (Bool) -> Void)?
  public var onOutputRoute: (@MainActor (CallOutputRoute) -> Void)?
  public var onAnswer: (@MainActor (CallRing) -> Void)?
  public var onDecline: (@MainActor (CallRing) -> Void)?
  public var onRinging: (@MainActor (CallRing) -> Void)?
  public var onIncomingEnded: (@MainActor (String) -> Void)?
  private let provider: CXProvider
  private let controller = CXCallController()
  private let rings: CallRingDispatcher
  private var endingFromApp: Set<UUID> = []
  private var identities = CallIdentities()
  private var callId: UUID?

  public override init() {
    let configuration = CXProviderConfiguration()
    configuration.supportsVideo = true
    configuration.maximumCallGroups = 1
    configuration.maximumCallsPerCallGroup = 1
    configuration.supportedHandleTypes = [.generic]
    configuration.includesCallsInRecents = true
    let provider = CXProvider(configuration: configuration)
    self.provider = provider
    rings = CallRingDispatcher(provider: CXCallAdapter(provider: provider))
    super.init()
    rings.onFinished = { [weak self] roomId in
      self?.onIncomingEnded?(roomId)
    }
    provider.setDelegate(self, queue: nil)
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
    if delivery == .ringing { onRinging?(ring) }
    return delivery
  }

  public func acknowledgePush(_ ring: CallRing, as delivery: CallRingDelivery) async {
    await rings.acknowledge(ring, as: delivery)
  }

  public func reportUnusable() async {
    let id = UUID()
    try? await provider.reportNewIncomingCall(with: id, update: CXCallUpdate())
    provider.reportCall(with: id, endedAt: Date(), reason: .failed)
  }

  public func endPendingAnswer() {
    guard let id = identities.takeAnswer() else { return }
    provider.reportCall(with: id, endedAt: Date(), reason: .failed)
  }

  public func endIncoming(roomId: String) {
    rings.endRoom(roomId)
  }

  public func reportStarted(_ id: UUID, roomId: String, title: String) async {
    callId = id
    if identities.start(id) != nil { return }
    let handle = CXHandle(type: .generic, value: roomId)
    let action = CXStartCallAction(call: id, handle: handle)
    action.isVideo = true
    action.contactIdentifier = title
    try? await controller.request(CXTransaction(action: action))
    let update = CXCallUpdate()
    CallRecentsIdentity.apply(update, handle: roomId, title: title, hasVideo: true)
    provider.reportCall(with: id, updated: update)
    provider.reportOutgoingCall(with: id, startedConnectingAt: Date())
  }

  public func reportConnected(_ id: UUID) {
    guard !identities.isAnswered(id) else { return }
    provider.reportOutgoingCall(with: id, connectedAt: Date())
  }

  public func reportEnded(_ id: UUID) async {
    if callId == id { callId = nil }
    let systemId = identities.systemId(for: id)
    identities.end(id)
    endingFromApp.insert(systemId)
    do {
      try await controller.request(CXTransaction(action: CXEndCallAction(call: systemId)))
    } catch {
      endingFromApp.remove(systemId)
      provider.reportCall(with: systemId, endedAt: Date(), reason: .remoteEnded)
    }
    Self.deactivateAudio()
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
    let action = CXSetMutedCallAction(call: identities.systemId(for: callId), muted: muted)
    let controller = controller
    Task { try? await controller.request(CXTransaction(action: action)) }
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

  fileprivate func endedBySystem(_ id: UUID) {
    if rings.consumeAcknowledgement(id) { return }
    if let ring = rings.decline(id) {
      identities.dropAnswer(id)
      onDecline?(ring)
      return
    }
    if rings.ring(forCall: id) != nil { return }
    if endingFromApp.remove(id) == nil {
      onEndedBySystem?(identities.appId(for: id))
    }
  }

  fileprivate func answered(_ id: UUID) {
    guard let ring = rings.answer(id) else { return }
    identities.answer(id)
    onAnswer?(ring)
  }
}

private enum CallRecentsIdentity {
  static func apply(_ update: CXCallUpdate, handle: String, title: String, hasVideo: Bool) {
    update.remoteHandle = CXHandle(type: .generic, value: handle)
    update.localizedCallerName = title
    update.hasVideo = hasVideo
  }
}

@MainActor
private final class CXCallAdapter: CallRingProviding {
  private let provider: CXProvider

  init(provider: CXProvider) {
    self.provider = provider
  }

  func reportIncoming(_ call: ReportedCall) async throws {
    let update = CXCallUpdate()
    CallRecentsIdentity.apply(
      update, handle: call.handle, title: call.callerName, hasVideo: call.hasVideo)
    update.supportsHolding = false
    update.supportsGrouping = false
    update.supportsUngrouping = false
    update.supportsDTMF = false
    try await provider.reportNewIncomingCall(with: call.id, update: update)
  }

  func end(_ id: UUID, reason: CallRingEnd) {
    provider.reportCall(with: id, endedAt: Date(), reason: cxReason(reason))
  }

  private func cxReason(_ reason: CallRingEnd) -> CXCallEndedReason {
    switch reason {
    case .unanswered: .unanswered
    case .failed: .failed
    case .remoteEnded: .remoteEnded
    case .answeredElsewhere: .answeredElsewhere
    }
  }
}

extension CallKitReporter: CXProviderDelegate {
  nonisolated public func providerDidReset(_ provider: CXProvider) {}

  nonisolated public func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
    let video = action.isVideo
    MainActor.assumeIsolated {
      Self.activateAudio(video: video)
      publishCurrentRoute()
    }
    action.fulfill()
  }

  nonisolated public func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
    let id = action.callUUID
    MainActor.assumeIsolated {
      let plan = CallAudioPlan.forRing(isVoice: rings.ring(forCall: id)?.isVoice)
      Self.activateAudio(video: plan.video)
      answered(id)
      publishCurrentRoute()
    }
    action.fulfill()
  }

  nonisolated public func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
    let id = action.callUUID
    action.fulfill()
    MainActor.assumeIsolated { endedBySystem(id) }
  }

  nonisolated public func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
    let muted = action.isMuted
    MainActor.assumeIsolated { onMicrophoneMuted?(muted) }
    action.fulfill()
  }

  nonisolated public func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
    action.fail()
  }
}
