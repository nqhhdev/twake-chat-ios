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

public struct LogRecordingState: Sendable, Equatable {
  public let isOn: Bool
  public let needsRelaunch: Bool

  public init(isOn: Bool = false, needsRelaunch: Bool = false) {
    self.isOn = isOn
    self.needsRelaunch = needsRelaunch
  }
}

public protocol ProblemReporting: Sendable {
  func recordingState() async -> LogRecordingState
  func setRecording(_ isOn: Bool) async -> LogRecordingState
  func logFiles() async -> [ProblemLogFile]
  func makeReport(description: String, includeLogs: Bool) async throws -> URL
  func discardReport() async
}
