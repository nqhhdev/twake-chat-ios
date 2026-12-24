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
      if isReplayed.withLock({ $0 }) { register.queue(transactionId) }
    case .retryEvent(let transactionId):
      register.queue(transactionId)
    case .mediaUpload(let relatedTo, _, _, _):
      register.queue(relatedTo)
    case .sentEvent(let transactionId, _), .cancelledLocalEvent(let transactionId):
      register.dequeue(transactionId)
    case .sendError(let transactionId, _, let isRecoverable):
      if !isRecoverable { register.dequeue(transactionId) }
    case .replacedLocalEvent:
      break
    }
  }
}

extension ClientProxy {
  func watchSends(into register: SendRegister) async -> TaskHandle? {
    let watch = SendQueueWatch(register: register)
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
