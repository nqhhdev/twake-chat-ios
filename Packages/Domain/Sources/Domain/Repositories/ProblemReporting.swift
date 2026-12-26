import Foundation

public struct ProblemLogFile: Sendable, Equatable, Identifiable {
  public let name: String
  public let size: Int

  public var id: String { name }

  public init(name: String, size: Int) {
    self.name = name
    self.size = size
  }
}

public protocol ProblemReporting: Sendable {
  func logFiles() async -> [ProblemLogFile]
  func makeReport(description: String, includeLogs: Bool) async throws -> URL
  func discardReport() async
}
