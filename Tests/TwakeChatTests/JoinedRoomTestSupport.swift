import Testing

@testable import MatrixData

extension ClientProxy {
  func waitForJoinedRoom(id: String) async throws {
    let isJoined = try await hasJoinedRoom(id: id, timeout: .seconds(120))
    try #require(isJoined)
  }
}
