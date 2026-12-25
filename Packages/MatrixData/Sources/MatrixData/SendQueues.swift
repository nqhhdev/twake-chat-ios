import Foundation
import MatrixRustSDK
import os

enum SendQueues {
  static func queued(_ client: Client) async -> [String: [String]]? {
    let listener = QueuedSends()
    do {
      try await client.subscribeToSendQueueUpdates(listener: listener).cancel()
    } catch {
      DebugLog.failure("queuedSends", error)
      return nil
    }
    return listener.byRoom
  }

  static func prepare(_ room: Room) async -> Bool {
    do {
      try await room.subscribeToSendQueueUpdates(listener: IgnoredSends()).cancel()
      return true
    } catch {
      DebugLog.failure("prepareSendQueue", error)
      return false
    }
  }
}

private final class QueuedSends: SendQueueRoomUpdateListener {
  private let found = OSAllocatedUnfairLock<[String: [String]]>(initialState: [:])

  var byRoom: [String: [String]] { found.withLock { $0 } }

  func onUpdate(roomId: String, update: RoomSendQueueUpdate) {
    guard case .newLocalEvent(let transactionId) = update else { return }
    found.withLock { $0[roomId, default: []].append(transactionId) }
  }
}

private final class IgnoredSends: SendQueueListener {
  func onUpdate(update: RoomSendQueueUpdate) {}
}
