import XCTest

extension E2ERest {
  static func alice() async throws -> E2ERest {
    try await login(user: E2EConfig.user, password: E2EConfig.password)
  }

  static func peer() async throws -> E2ERest {
    try await login(user: E2EConfig.peerLocalpart, password: E2EConfig.password)
  }

  func createRoom(name: String) async throws -> String {
    try await createRoom(name: name, alias: "e2e-\(UUID().uuidString.lowercased())")
  }

  func invite(_ userId: String, to roomId: String) async throws {
    _ = try await Self.call(
      "POST", "rooms/\(roomId)/invite", token: token, ["user_id": userId])
  }

  func join(_ roomId: String) async throws {
    _ = try await Self.call("POST", "join/\(roomId)", token: token, [:])
  }

  func sendForEventId(_ text: String, in roomId: String) async throws -> String {
    let reply = try await Self.call(
      "PUT", "rooms/\(roomId)/send/m.room.message/\(UUID().uuidString)", token: token,
      ["msgtype": "m.text", "body": text])
    guard let eventId = reply["event_id"] as? String else { throw URLError(.cannotParseResponse) }
    return eventId
  }

  func markRead(_ eventId: String, in roomId: String) async throws {
    _ = try await Self.call(
      "POST", "rooms/\(roomId)/read_markers", token: token,
      ["m.fully_read": eventId, "m.read": eventId])
  }
}
