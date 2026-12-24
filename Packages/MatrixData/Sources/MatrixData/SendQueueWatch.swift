import Foundation
import MatrixRustSDK
import os

final class SendQueueWatch: SendQueueRoomUpdateListener {
  private let register: SendRegister
  private let isReplayed = OSAllocatedUnfairLock(initialState: false)

  init(register: SendRegister) {
    self.register = register
  }

  func replayEnded() {
    isReplayed.withLock { $0 = true }
  }

  func onUpdate(roomId: String, update: RoomSendQueueUpdate) {
    switch update {
    case .newLocalEvent(let transactionId):
      if isReplayed.withLock({ $0 }) {
        register.queue(transactionId, in: roomId)
      } else {
        register.block(roomId, at: transactionId, recovers: false)
      }
    case .sentEvent(let transactionId, _):
      register.sent(transactionId, in: roomId)
    case .cancelledLocalEvent(let transactionId):
      register.cancelled(transactionId, in: roomId)
    case .replacedLocalEvent(let transactionId):
      register.replaced(transactionId, in: roomId)
    case .sendError(let transactionId, _, let isRecoverable):
      register.block(roomId, at: transactionId, recovers: isRecoverable)
    case .retryEvent:
      register.unblock(roomId)
    case .mediaUpload:
      break
    }
  }
}

extension ClientProxy {
  func watchSends(into register: SendRegister) async -> TaskHandle? {
    let watch = SendQueueWatch(register: register)
    queuesResumed.withLock { $0 = { register.unblockRecoverable() } }
    do {
      let handle = try await client.subscribeToSendQueueUpdates(listener: watch)
      watch.replayEnded()
      return handle
    } catch {
      DebugLog.failure("watchSends", error)
      return nil
    }
  }
}
