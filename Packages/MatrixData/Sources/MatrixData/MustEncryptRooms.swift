import Foundation
import MatrixRustSDK

struct MustEncryptRooms: Sendable {
  private static let lock = NSLock()

  let file: URL

  func add(_ roomId: String) throws {
    try Self.lock.withLock {
      try write(read().union([roomId]))
    }
  }

  func remove(_ roomId: String) {
    Self.lock.withLock {
      guard var rooms = try? read(), rooms.remove(roomId) != nil else { return }
      try? write(rooms)
    }
  }

  func contains(_ roomId: String) -> Bool {
    Self.lock.withLock {
      guard let rooms = try? read() else { return true }
      return rooms.contains(roomId)
    }
  }

  func allowsSending(into room: Room) async -> Bool {
    let roomId = room.id()
    guard contains(roomId) else { return true }
    if room.encryptionState() != .encrypted {
      guard (try? await room.latestEncryptionState()) == .encrypted else { return false }
    }
    remove(roomId)
    return true
  }

  private func read() throws -> Set<String> {
    guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
      return []
    }
    return try JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: file))
  }

  private func write(_ rooms: Set<String>) throws {
    try JSONEncoder().encode(rooms).write(to: file, options: .atomic)
  }
}

extension MatrixAuthenticationRepository {
  nonisolated var mustEncryptRooms: MustEncryptRooms {
    MustEncryptRooms(
      file: messageIndexURL.deletingLastPathComponent()
        .appending(path: "must-encrypt-rooms.json", directoryHint: .notDirectory))
  }

  public func allowsSending(roomId: String) async -> Bool {
    let rooms = mustEncryptRooms
    guard rooms.contains(roomId) else { return true }
    guard let room = try? clientProxy?.client.getRoom(roomId: roomId) else { return false }
    return await rooms.allowsSending(into: room)
  }
}
