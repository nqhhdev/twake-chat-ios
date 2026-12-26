import AVFoundation
import CallKit
import Domain
import Foundation

@MainActor
public final class CallKitProvider: NSObject, CallProviding {
  public weak var events: (any CallProviderEvents)?
  private let provider: CXProvider
  private let controller = CXCallController()

  public override init() {
    let configuration = CXProviderConfiguration()
    configuration.supportsVideo = true
    configuration.maximumCallGroups = 1
    configuration.maximumCallsPerCallGroup = 1
    configuration.supportedHandleTypes = [.generic]
    configuration.includesCallsInRecents = true
    provider = CXProvider(configuration: configuration)
    super.init()
    provider.setDelegate(self, queue: nil)
  }

  public func reportIncoming(_ id: UUID, update: CallProviderUpdate?) async throws {
    let call = update.map(cxUpdate) ?? CXCallUpdate()
    if update != nil {
      call.supportsHolding = false
      call.supportsGrouping = false
      call.supportsUngrouping = false
      call.supportsDTMF = false
    }
    try await provider.reportNewIncomingCall(with: id, update: call)
  }

  public func reportUpdated(_ id: UUID, update: CallProviderUpdate) {
    provider.reportCall(with: id, updated: cxUpdate(update))
  }

  public func reportStartedConnecting(_ id: UUID) {
    provider.reportOutgoingCall(with: id, startedConnectingAt: Date())
  }

  public func reportConnected(_ id: UUID) {
    provider.reportOutgoingCall(with: id, connectedAt: Date())
  }

  public func reportEnded(_ id: UUID, reason: CallRingEnd) {
    provider.reportCall(with: id, endedAt: Date(), reason: cxReason(reason))
  }

  public func requestStart(_ id: UUID, update: CallProviderUpdate) async throws {
    let handle = CXHandle(type: .generic, value: update.handle)
    let action = CXStartCallAction(call: id, handle: handle)
    action.isVideo = update.hasVideo
    action.contactIdentifier = update.title
    try await controller.request(CXTransaction(action: action))
  }

  public func requestEnd(_ id: UUID) async throws {
    try await controller.request(CXTransaction(action: CXEndCallAction(call: id)))
  }

  public func requestMuted(_ id: UUID, muted: Bool) async throws {
    try await controller.request(
      CXTransaction(action: CXSetMutedCallAction(call: id, muted: muted)))
  }

  public func setListsCallsInRecents(_ lists: Bool) {
    let configuration = provider.configuration
    configuration.includesCallsInRecents = lists
    provider.configuration = configuration
  }

  private func cxUpdate(_ update: CallProviderUpdate) -> CXCallUpdate {
    let call = CXCallUpdate()
    call.remoteHandle = CXHandle(type: .generic, value: update.handle)
    call.localizedCallerName = update.title
    call.hasVideo = update.hasVideo
    return call
  }

  private func cxReason(_ reason: CallRingEnd) -> CXCallEndedReason {
    switch reason {
    case .unanswered: .unanswered
    case .failed: .failed
    case .remoteEnded: .remoteEnded
    case .answeredElsewhere: .answeredElsewhere
    case .declinedElsewhere: .declinedElsewhere
    }
  }
}

extension CallKitProvider: CXProviderDelegate {
  nonisolated public func providerDidReset(_ provider: CXProvider) {
    MainActor.assumeIsolated { events?.providerReset() }
  }

  nonisolated public func provider(
    _ provider: CXProvider, didActivate audioSession: AVAudioSession
  ) {
    MainActor.assumeIsolated { events?.providerActivatedAudio() }
  }

  nonisolated public func provider(
    _ provider: CXProvider, didDeactivate audioSession: AVAudioSession
  ) {
    MainActor.assumeIsolated { events?.providerDeactivatedAudio() }
  }

  nonisolated public func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
    let video = action.isVideo
    MainActor.assumeIsolated { events?.providerStarted(video: video) }
    action.fulfill()
  }

  nonisolated public func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
    let id = action.callUUID
    MainActor.assumeIsolated { events?.providerAnswered(id) }
    action.fulfill()
  }

  nonisolated public func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
    let id = action.callUUID
    action.fulfill()
    MainActor.assumeIsolated { events?.providerEnded(id) }
  }

  nonisolated public func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
    let muted = action.isMuted
    MainActor.assumeIsolated { events?.providerMuted(muted) }
    action.fulfill()
  }

  nonisolated public func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
    action.fail()
  }
}
