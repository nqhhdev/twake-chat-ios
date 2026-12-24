import Foundation

public protocol LeaveCheckRepository: Sendable {
  func leaveStanding(roomId: String) async -> LeaveStanding?
  func unsentInRoom(roomId: String) async -> LeaveUnsent?
  func scheduledCount(roomId: String) async -> Int?
}

extension LeaveCheckRepository {
  public func leaveStanding(roomId: String) async -> LeaveStanding? { nil }
  public func unsentInRoom(roomId: String) async -> LeaveUnsent? { nil }
  public func scheduledCount(roomId: String) async -> Int? { nil }
}

public struct LeaveCandidate: Sendable, Equatable {
  public let id: String
  public let name: String

  public init(id: String, name: String) {
    self.id = id
    self.name = name
  }
}

public enum LeaveCheck {
  public typealias Deadline = @Sendable () async -> Void

  public static let defaultDeadline: Deadline = {
    try? await Task.sleep(for: .seconds(4))
  }

  public static func warning(
    for rooms: [LeaveCandidate], in repository: any LeaveCheckRepository,
    deadline: @escaping Deadline = defaultDeadline
  ) async -> LeaveWarning {
    let facts = await withTaskGroup(of: (Int, LeaveFacts).self) { group in
      for (index, room) in rooms.enumerated() {
        group.addTask { (index, await Self.facts(of: room, in: repository, deadline: deadline)) }
      }
      var found: [(Int, LeaveFacts)] = []
      for await entry in group { found.append(entry) }
      return found.sorted { $0.0 < $1.0 }.map(\.1)
    }
    return LeaveWarning(facts)
  }

  private static func facts(
    of room: LeaveCandidate, in repository: any LeaveCheckRepository,
    deadline: @escaping Deadline
  ) async -> LeaveFacts {
    async let standing = bounded(deadline) { await repository.leaveStanding(roomId: room.id) }
    async let unsent = bounded(deadline) { await repository.unsentInRoom(roomId: room.id) }
    async let scheduled = bounded(deadline) { await repository.scheduledCount(roomId: room.id) }
    return await LeaveFacts(
      name: room.name, standing: standing, unsent: unsent, scheduled: scheduled)
  }

  private static func bounded<Value: Sendable>(
    _ deadline: @escaping Deadline, _ work: @escaping @Sendable () async -> Value?
  ) async -> Value? {
    let (answers, continuation) = AsyncStream<Value?>.makeStream()
    let check = Task { continuation.yield(await work()) }
    let timer = Task {
      await deadline()
      continuation.yield(nil)
    }
    var iterator = answers.makeAsyncIterator()
    let first = await iterator.next() ?? nil
    check.cancel()
    timer.cancel()
    return first
  }
}
