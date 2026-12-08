import AVFoundation
import CallKit
import Domain
import Foundation

@MainActor
public final class CallKitReporter: NSObject, CallSystemReporting {
  public static let shared = CallKitReporter()

  public var onEndedBySystem: (@MainActor (UUID) -> Void)?
  public var onAnswer: (@MainActor (CallRing) -> Void)?
  public var onDecline: (@MainActor (CallRing) -> Void)?
  private let provider: CXProvider
  private let controller = CXCallController()
  private let rings: CallRingDispatcher
  private var endingFromApp: Set<UUID> = []
  private var identities = CallIdentities()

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
    provider.setDelegate(self, queue: nil)
  }

  @discardableResult
  public func reportIncoming(_ ring: CallRing) async -> CallRingDelivery {
    await rings.reportIncoming(ring)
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
    if identities.start(id) != nil { return }
    let handle = CXHandle(type: .generic, value: roomId)
    let action = CXStartCallAction(call: id, handle: handle)
    action.isVideo = true
    action.contactIdentifier = title
    try? await controller.request(CXTransaction(action: action))
    let update = CXCallUpdate()
    update.remoteHandle = handle
    update.localizedCallerName = title
    update.hasVideo = true
    provider.reportCall(with: id, updated: update)
    provider.reportOutgoingCall(with: id, startedConnectingAt: Date())
  }

  public func reportConnected(_ id: UUID) {
    guard !identities.isAnswered(id) else { return }
    provider.reportOutgoingCall(with: id, connectedAt: Date())
  }

  public func reportEnded(_ id: UUID) async {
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

  static func activateAudio() {
    let session = AVAudioSession.sharedInstance()
    try? session.setCategory(
      .playAndRecord, mode: .videoChat,
      options: [.allowBluetoothA2DP, .defaultToSpeaker])
    try? session.setActive(true)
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

@MainActor
private final class CXCallAdapter: CallRingProviding {
  private let provider: CXProvider

  init(provider: CXProvider) {
    self.provider = provider
  }

  func reportIncoming(_ call: ReportedCall) async throws {
    let update = CXCallUpdate()
    update.remoteHandle = CXHandle(type: .generic, value: call.handle)
    update.localizedCallerName = call.callerName
    update.hasVideo = call.hasVideo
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
    MainActor.assumeIsolated { Self.activateAudio() }
    action.fulfill()
  }

  nonisolated public func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
    let id = action.callUUID
    MainActor.assumeIsolated {
      Self.activateAudio()
      answered(id)
    }
    action.fulfill()
  }

  nonisolated public func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
    let id = action.callUUID
    action.fulfill()
    MainActor.assumeIsolated { endedBySystem(id) }
  }

  nonisolated public func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
    action.fulfill()
  }

  nonisolated public func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
    action.fail()
  }
}
