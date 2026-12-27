import Testing

@testable import MatrixData

extension ClientProxy {
  func waitForJoinedRoom(id: String) async throws {
    let isJoined = try await hasJoinedRoom(id: id, timeout: TestLimits.slowRunner)
    try #require(isJoined)
  }
}
