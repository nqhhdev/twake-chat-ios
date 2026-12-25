import Testing

@testable import MatrixData

enum TestLimits {
  static let slowRunner = Duration.seconds(120)
}

extension ClientProxy {
  func waitForJoinedRoom(id: String) async throws {
    let isJoined = try await hasJoinedRoom(id: id, timeout: TestLimits.slowRunner)
    try #require(isJoined)
  }
}
