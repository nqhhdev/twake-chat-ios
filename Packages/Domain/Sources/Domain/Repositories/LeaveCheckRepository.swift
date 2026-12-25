import Foundation

public protocol LeaveCheckRepository: Sendable {
  func leaveStanding(roomId: String) async -> LeaveStanding?
  func unsentInRooms(_ roomIds: [String]) async -> [String: LeaveUnsent]?
  func scheduledCounts(in roomIds: [String]) async -> [String: Int]?
}

extension LeaveCheckRepository {
  public func leaveStanding(roomId: String) async -> LeaveStanding? { nil }
  public func unsentInRooms(_ roomIds: [String]) async -> [String: LeaveUnsent]? { nil }
  public func scheduledCounts(in roomIds: [String]) async -> [String: Int]? { nil }
}

public struct LeaveCandidate: Sendable, Equatable {
  public let id: String
  public let name: String

  public init(id: String, name: String) {
    self.id = id
    self.name = name
  }
}

public enum LeaveRead: Sendable, Equatable {
  case standing
  case unsent
  case scheduled
}

public enum LeaveCheck {
  public typealias Deadline = @Sendable (LeaveRead) async -> Void

  public static let defaultDeadline: Deadline = { _ in
    try? await Task.sleep(for: .seconds(4))
  }

  public static func warning(
    for rooms: [LeaveCandidate], in repository: any LeaveCheckRepository,
    deadline: @escaping Deadline = defaultDeadline
  ) async -> LeaveWarning {
    let ids = rooms.map(\.id)
    async let unsent = bounded(.unsent, deadline) {
      await repository.unsentInRooms(ids)
    }
    async let scheduled = bounded(.scheduled, deadline) {
      await repository.scheduledCounts(in: ids)
    }
    async let standings = standings(of: ids, in: repository, deadline: deadline)
    let (unsentRooms, scheduledRooms, found) = await (unsent, scheduled, standings)
    return LeaveWarning(
      rooms.map { room in
        LeaveFacts(
          name: room.name, standing: found[room.id],
          unsent: unsentRooms.map { $0[room.id] ?? LeaveUnsent() },
          scheduled: scheduledRooms.map { $0[room.id] ?? 0 })
      })
  }

  private static func standings(
    of ids: [String], in repository: any LeaveCheckRepository, deadline: @escaping Deadline
  ) async -> [String: LeaveStanding] {
    await withTaskGroup(of: (String, LeaveStanding?).self) { group in
      for id in ids {
        group.addTask {
          let standing = await bounded(.standing, deadline) {
            await repository.leaveStanding(roomId: id)
          }
          return (id, standing)
        }
      }
      var found: [String: LeaveStanding] = [:]
      for await (id, standing) in group { found[id] = standing }
      return found
    }
  }

  private static func bounded<Value: Sendable>(
    _ read: LeaveRead, _ deadline: @escaping Deadline,
    _ work: @escaping @Sendable () async -> Value?
  ) async -> Value? {
    let (answers, continuation) = AsyncStream<Value?>.makeStream()
    let check = Task { continuation.yield(await work()) }
    let timer = Task {
      await deadline(read)
      continuation.yield(nil)
    }
    var iterator = answers.makeAsyncIterator()
    let first = await iterator.next() ?? nil
    check.cancel()
    timer.cancel()
    return first
  }
}
