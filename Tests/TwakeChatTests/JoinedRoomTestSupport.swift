import Testing

@testable import MatrixData

enum TestLimits {
  static let slowRunnerSeconds = 120
  static let slowRunner = Duration.seconds(slowRunnerSeconds)
}

extension ClientProxy {
  func waitForJoinedRoom(id: String) async throws {
    let isJoined = try await hasJoinedRoom(id: id, timeout: TestLimits.slowRunner)
    try #require(isJoined)
  }
}
