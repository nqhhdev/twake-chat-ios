import Foundation
import MatrixRustSDK
import os

struct HeldSendQueues: Sendable {
  private static let lock = NSLock()

  let file: URL

  func all() -> Set<String> {
    Self.lock.withLock { read() }
  }

  func contains(_ roomId: String) -> Bool { all().contains(roomId) }

  func add(_ roomId: String) {
    Self.lock.withLock { write(read().union([roomId])) }
  }

  func remove(_ roomId: String) {
    Self.lock.withLock {
      var rooms = read()
      guard rooms.remove(roomId) != nil else { return }
      write(rooms)
    }
  }

  private func read() -> Set<String> {
    guard let data = try? Data(contentsOf: file) else { return [] }
    return (try? JSONDecoder().decode(Set<String>.self, from: data)) ?? []
  }

  private func write(_ rooms: Set<String>) {
    do { try JSONEncoder().encode(rooms).write(to: file, options: .atomic) } catch {
      DebugLog.failure("writeHeldSendQueues", error)
    }
  }
}

extension MatrixAuthenticationRepository {
  nonisolated var heldSendQueues: HeldSendQueues {
    HeldSendQueues(
      file: messageIndexURL.deletingLastPathComponent()
        .appending(path: "held-send-queues.json", directoryHint: .notDirectory))
  }
}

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

  static func turnOn(_ client: Client, holds: HeldSendQueues?) async {
    let held = holds?.all() ?? []
    guard !held.isEmpty else { return await client.enableAllSendQueues(enable: true) }
    guard let queued = await queued(client) else { return }
    for roomId in held where queued[roomId] == nil { holds?.remove(roomId) }
    guard !held.isDisjoint(with: queued.keys) else {
      return await client.enableAllSendQueues(enable: true)
    }
    for roomId in queued.keys {
      guard let room = try? client.getRoom(roomId: roomId), await prepare(room) else { continue }
      room.enableSendQueue(enable: !held.contains(roomId))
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
