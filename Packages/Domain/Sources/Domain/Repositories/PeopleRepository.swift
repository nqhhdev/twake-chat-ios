import Foundation

/// A person found in the homeserver's user directory.
public struct Person: Sendable, Equatable, Identifiable, Hashable {
  /// The Matrix user id.
  public let id: String
  public let displayName: String?

  public init(id: String, displayName: String?) {
    self.id = id
    self.displayName = displayName
  }

  public var name: String { displayName.flatMap { $0.isEmpty ? nil : $0 } ?? id }
}

public struct PublicGroupOption: Sendable, Equatable {
  public let serverName: String
  public let federates: Bool

  public init(serverName: String, federates: Bool) {
    self.serverName = serverName
    self.federates = federates
  }

  public func canJoin(_ userId: String) -> Bool {
    federates || userId.drop { $0 != ":" }.dropFirst() == serverName[...]
  }
}

public enum PeopleError: Error, Sendable, Equatable {
  case notSignedIn
  case requestFailed
  case notEncrypted
}

/// Finds people and starts chats with them, as the Flutter new chat and new group pages do. Implemented in MatrixData;
/// no SDK type appears here (ADR 0006).
public protocol PeopleRepository: Sendable {
  /// People whose name or Matrix id matches the search text, from the homeserver's user directory.
  func search(_ text: String) async throws(PeopleError) -> [Person]

  /// The direct chat with `userId`: the existing one, or a new encrypted one inviting them. Returns the room id.
  func directChat(with userId: String) async throws(PeopleError) -> String

  /// The direct chat with `userId` when there is one already. Never creates a room: a chat with someone new stays a
  /// draft until its first message (Flutter `chat_draft`).
  func existingDirectChat(with userId: String) async -> String?

  func callableDirectChat(with userId: String) async throws(PeopleError) -> String

  /// Creates the direct chat with `userId` (or takes the existing one) and sends `firstMessage` in it. Returns the
  /// room id.
  func startDirectChat(with userId: String, firstMessage: String) async throws(PeopleError)
    -> String

  /// A new private, encrypted group named `name` that invites `userIds`. Returns the room id.
  func createGroup(name: String, inviting userIds: [String]) async throws(PeopleError) -> String

  func publicGroupOption() async -> PublicGroupOption?

  func createPublicGroup(name: String, inviting userIds: [String]) async throws(PeopleError)
    -> String

  /// A new Broadcast (`app.twake.chat.page`) that invites `userIds`. Returns the room id.
  func createBroadcast(_ draft: BroadcastDraft, inviting userIds: [String])
    async throws(PeopleError)
    -> String
}

extension PeopleRepository {
  public func publicGroupOption() async -> PublicGroupOption? { nil }

  public func createPublicGroup(name: String, inviting userIds: [String]) async throws(PeopleError)
    -> String
  {
    throw .requestFailed
  }

  public func existingDirectChat(with userId: String) async -> String? { nil }

  public func callableDirectChat(with userId: String) async throws(PeopleError) -> String {
    try await directChat(with: userId)
  }

  public func startDirectChat(with userId: String, firstMessage: String) async throws(PeopleError)
    -> String
  {
    throw .requestFailed
  }

  public func createBroadcast(_ draft: BroadcastDraft, inviting userIds: [String])
    async throws(PeopleError) -> String
  {
    throw .requestFailed
  }
}
