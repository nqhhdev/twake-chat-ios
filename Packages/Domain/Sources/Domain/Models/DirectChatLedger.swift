import Foundation

public struct DirectChatSteps: Sendable {
  let find: @Sendable () async -> String?
  let create: @Sendable () async throws(PeopleError) -> String
  public let isLeft: @Sendable (String) async -> Bool

  public init(
    find: @escaping @Sendable () async -> String?,
    create: @escaping @Sendable () async throws(PeopleError) -> String,
    isLeft: @escaping @Sendable (String) async -> Bool
  ) {
    self.find = find
    self.create = create
    self.isLeft = isLeft
  }
}

public actor DirectChatLedger {
  private struct Key: Hashable {
    let account: String
    let userId: String
  }

  private var created: [Key: String] = [:]
  private var opening: [Key: Task<Result<String, PeopleError>, Never>] = [:]

  public init() {}

  public func createdChat(
    account: String, userId: String, isLeft: @Sendable (String) async -> Bool
  ) async -> String? {
    let key = Key(account: account, userId: userId)
    guard let roomId = created[key] else { return nil }
    guard await isLeft(roomId) else { return roomId }
    if created[key] == roomId { created[key] = nil }
    return nil
  }

  public func directChat(
    account: String, userId: String, steps: DirectChatSteps
  ) async throws(PeopleError) -> String {
    let key = Key(account: account, userId: userId)
    let task = opening[key] ?? Task { await self.open(key, steps: steps) }
    opening[key] = task
    return try await task.value.get()
  }

  public func callableChat(
    account: String, userId: String, steps: DirectChatSteps,
    waitUntilReady: @Sendable (String) async -> Bool
  ) async throws(PeopleError) -> String {
    let roomId = try await directChat(account: account, userId: userId, steps: steps)
    guard created[Key(account: account, userId: userId)] == roomId else { return roomId }
    guard await waitUntilReady(roomId) else { throw .requestFailed }
    return roomId
  }

  private func open(_ key: Key, steps: DirectChatSteps) async -> Result<String, PeopleError> {
    defer { opening[key] = nil }
    if let made = await createdChat(
      account: key.account, userId: key.userId, isLeft: steps.isLeft)
    {
      return .success(made)
    }
    if let found = await steps.find() { return .success(found) }
    do throws(PeopleError) {
      let roomId = try await steps.create()
      created[key] = roomId
      return .success(roomId)
    } catch {
      return .failure(error)
    }
  }
}
