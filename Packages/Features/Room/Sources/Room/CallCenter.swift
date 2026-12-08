import Foundation
import Observation

@MainActor @Observable
public final class CallCenter {
  public static let shared = CallCenter()

  public private(set) var call: ActiveCall?
  public private(set) var roomId: String?
  public private(set) var isMinimized = false
  public var pendingJoinRoomId: String?

  @ObservationIgnored private var system: (any CallSystemReporting)?
  @ObservationIgnored private var generation = 0

  public init() {}

  public func isInCall(roomId: String) -> Bool {
    call != nil && self.roomId == roomId
  }

  func start(_ call: ActiveCall, roomId: String, system: (any CallSystemReporting)?) async {
    await endUnlocked()
    generation += 1
    let token = generation
    self.call = call
    self.roomId = roomId
    self.system = system
    isMinimized = false
    system?.onEndedBySystem = { id in
      guard self.call?.id == id else { return }
      Task { await self.end() }
    }
    await system?.reportStarted(call.id, roomId: roomId, title: call.title)
    if generation != token {
      await call.session.end()
    }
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

  public func fromWidget(_ message: String) async {
    guard let call else { return }
    if await call.fromWidget(message) {
      system?.reportConnected(call.id)
    }
    if call.hasEnded {
      await end()
    }
  }

  public func end() async {
    await endUnlocked()
  }

  private func endUnlocked() async {
    guard let call else { return }
    let token = generation
    let system = self.system
    self.call = nil
    roomId = nil
    self.system = nil
    isMinimized = false
    call.markEnded()
    await call.session.end()
    guard generation == token else { return }
    await system?.reportEnded(call.id)
  }
}
