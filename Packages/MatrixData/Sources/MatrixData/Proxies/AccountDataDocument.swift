import Domain
import Foundation
import MatrixRustSDK

enum AccountDataRead: Sendable, Equatable {
  case missing
  case content(String)
  case unavailable
}

enum AccountDataError: Error {
  case notSignedIn
  case unusable
}

struct AccountDataSnapshot: Sendable {
  var fresh: String?
  var pending: String?
  var store: String?
}

protocol AccountDataAccess: Sendable {
  func storedAccountData(eventType: String) async -> String?
  func serverAccountData(eventType: String) async -> AccountDataRead
  func readStoredAccountData(eventType: String) async throws -> String?
  func setAccountData(eventType: String, content: String) async throws
}

extension AccountDataAccess {
  func readStoredAccountData(eventType: String) async throws -> String? {
    await storedAccountData(eventType: eventType)
  }
}

struct SDKAccountDataAccess: AccountDataAccess {
  let client: @Sendable () async -> Client?

  func storedAccountData(eventType: String) async -> String? {
    guard let client = await client() else { return nil }
    return try? await client.accountData(eventType: eventType)
  }

  func readStoredAccountData(eventType: String) async throws -> String? {
    guard let client = await client() else { throw NotificationScheduleError.requestFailed }
    return try await client.accountData(eventType: eventType)
  }

  func serverAccountData(eventType: String) async -> AccountDataRead {
    guard let client = await client(), let userId = try? client.userId() else {
      return .unavailable
    }
    let path =
      "user/\(ClientServerRequest.encode(userId))/account_data/"
      + ClientServerRequest.encode(eventType)
    guard let request = ClientServerRequest.make(client: client, path: path) else {
      return .unavailable
    }
    guard let (status, data) = await ClientServerRequest.answer(request) else {
      return .unavailable
    }
    if status == 404 { return .missing }
    guard status == 200, let text = String(data: data, encoding: .utf8), !text.isEmpty else {
      return .unavailable
    }
    return .content(text)
  }

  func setAccountData(eventType: String, content: String) async throws {
    guard let client = await client() else { throw AccountDataError.notSignedIn }
    try await client.setAccountData(eventType: eventType, content: content)
  }
}

actor AccountDataDocument {
  private let eventType: String
  private let access: any AccountDataAccess
  private var tail: Task<Void, Error>?
  private var pending: String?
  private var observed: AccountDataRead = .unavailable

  init(eventType: String, access: any AccountDataAccess) {
    self.eventType = eventType
    self.access = access
  }

  func content() async -> String? {
    let stored = await access.storedAccountData(eventType: eventType)
    if let pending, AccountDataJSON.same(stored, pending) {
      self.pending = nil
      return stored
    }
    return pending ?? stored
  }

  func update(_ change: @escaping @Sendable (AccountDataSnapshot) -> String?) async throws {
    let previous = tail
    let task = Task { () throws -> Void in
      _ = try? await previous?.value
      let stored = await self.access.storedAccountData(eventType: self.eventType)
      if let pending = self.pending, AccountDataJSON.same(stored, pending) {
        self.pending = nil
      }
      let remote = await self.access.serverAccountData(eventType: self.eventType)
      let fresh = Self.base(
        pending: self.pending, observed: self.observed, remote: remote, stored: stored)
      let snapshot = AccountDataSnapshot(fresh: fresh, pending: self.pending, store: stored)
      guard let next = change(snapshot) else { throw AccountDataError.unusable }
      try await self.access.setAccountData(eventType: self.eventType, content: next)
      if remote != .unavailable { self.observed = remote }
      self.pending = next
    }
    tail = task
    try await task.value
  }

  private static func base(
    pending: String?, observed: AccountDataRead, remote: AccountDataRead, stored: String?
  ) -> String? {
    switch remote {
    case .unavailable:
      return pending ?? stored
    case .missing:
      guard let pending else { return nil }
      if case .content(let old) = observed, AccountDataJSON.same(old, pending) { return nil }
      return pending
    case .content(let server):
      guard let pending else { return server }
      if AccountDataJSON.same(server, pending) { return server }
      if case .content(let old) = observed, AccountDataJSON.same(server, old) { return pending }
      return server
    }
  }
}

private enum AccountDataJSON {
  static func same(_ lhs: String?, _ rhs: String?) -> Bool {
    canonical(lhs) == canonical(rhs)
  }

  static func canonical(_ text: String?) -> String? {
    guard let text, let data = text.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data),
      JSONSerialization.isValidJSONObject(object),
      let normalized = try? JSONSerialization.data(
        withJSONObject: object, options: [.sortedKeys])
    else { return text }
    return String(data: normalized, encoding: .utf8)
  }
}
