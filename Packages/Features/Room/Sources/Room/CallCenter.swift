import Foundation
import Observation

@MainActor @Observable
public final class CallCenter {
  public private(set) var call: ActiveCall?
  public private(set) var roomId: String?
  public private(set) var isMinimized = false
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
    guard call.hasEnded else { return }
    await serialized {
      guard self.call?.id == callId else { return }
      await self.endCurrent()
    }
  }

  public func end() async {
    await serialized { await self.endCurrent() }
  }

  private func begin(
    _ call: ActiveCall, roomId: String, system: (any CallSystemReporting)?
  ) async {
    await endCurrent()
    self.call = call
    self.roomId = roomId
    self.system = system
    isMinimized = false
    let id = call.id
    system?.onEndedBySystem = { endedId in
      Task { await self.endIfCurrent(endedId) }
    }
    await system?.reportStarted(id, roomId: roomId, title: call.title)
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
    self.call = nil
    roomId = nil
    self.system = nil
    isMinimized = false
    call.markEnded()
    await call.session.end()
    await system?.reportEnded(id)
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
