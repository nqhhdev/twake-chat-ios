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

  @ObservationIgnored private var system: (any CallSystemReporting)?
  @ObservationIgnored private var transitioning = false
  @ObservationIgnored private var waiters: [CheckedContinuation<Void, Never>] = []

  public init() {}

  public func isInCall(roomId: String) -> Bool {
    call != nil && self.roomId == roomId
  }

  func start(_ call: ActiveCall, roomId: String, system: (any CallSystemReporting)?) async {
    await serialized { await self.begin(call, roomId: roomId, system: system) }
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
    _ call: ActiveCall, roomId: String, system: (any CallSystemReporting)?
  ) async {
    await endCurrent()
    self.call = call
    self.roomId = roomId
    self.system = system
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

  private func endIfCurrent(_ callId: UUID) async {
    await serialized {
      guard self.call?.id == callId else { return }
      await self.endCurrent()
    }
  }

  private func endCurrent() async {
    guard let call else { return }
    let system = self.system
    let id = call.id
    unbind(system)
    self.call = nil
    roomId = nil
    self.system = nil
    microphoneMuted = false
    outputRoute = .speaker
    isMinimized = false
    call.markEnded()
    await call.session.end()
    await system?.reportEnded(id)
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
  }

  private func unbind(_ system: (any CallSystemReporting)?) {
    system?.onEndedBySystem = nil
    system?.onMicrophoneMuted = nil
    system?.onOutputRoute = nil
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
