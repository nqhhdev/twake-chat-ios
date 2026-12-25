import Testing

@testable import MatrixData

extension ClientProxy {
  func waitForJoinedRoom(id: String) async throws {
    let room = try #require(try await room(id: id, timeout: .seconds(120)))
    try #require(room.membership() == .joined)
  }
}
