import AppShared
import Domain
import Foundation
import MatrixData
import UIKit

struct ProblemReportService: ProblemReporting {
  private static let timer = LogRecording.inAppGroup().map {
    LogRecordingTimer(recording: $0)
  }

  let recording: LogRecording
  var logs: DiagnosticLogs { recording.logs }
  var bundle: ProblemReportBundle { ProblemReportBundle(logs: logs) }

  static func inAppGroup() -> ProblemReportService? {
    LogRecording.inAppGroup().map(ProblemReportService.init(recording:))
  }

  static func cleanUpAtLaunch(recording: LogRecording? = .inAppGroup()) {
    guard let recording else { return }
    Task.detached(priority: .utility) {
      ProblemReportBundle(logs: recording.logs).discard()
      recording.expire()
      recording.logs.sweep()
    }
    checkRecording()
  }

  static func checkRecording() {
    Task.detached(priority: .utility) {
      await timer?.refresh()
    }
  }

  @concurrent func recordingState() async -> LogRecordingState {
    recording.expire()
    let isOn = recording.isOn()
    return LogRecordingState(isOn: isOn, needsRelaunch: isOn && !MatrixPlatform.hasLogFileWriter)
  }

  @concurrent func setRecording(_ isOn: Bool) async -> LogRecordingState {
    if isOn {
      recording.start()
      MatrixPlatform.restartLogFiles()
    } else {
      recording.stop()
    }
    await Self.timer?.refresh()
    return await recordingState()
  }

  @concurrent func logFiles() async -> [ProblemLogFile] {
    recording.expire()
    logs.sweep()
    return logs.files().map { ProblemLogFile(name: $0.name, size: $0.size) }
  }

  @concurrent func makeReport(description: String, includeLogs: Bool) async throws -> URL {
    recording.expire()
    return try bundle.make(
      description: description, versions: Self.versions(), includeLogs: includeLogs)
  }

  @concurrent func discardReport() async {
    bundle.discard()
  }

  static func versions(bundle: Bundle = .main) -> String {
    let info = bundle.infoDictionary
    let version = info?["CFBundleShortVersionString"] as? String ?? "?"
    let build = info?["CFBundleVersion"] as? String ?? "?"
    var system = utsname()
    uname(&system)
    let model = withUnsafeBytes(of: &system.machine) { bytes in
      String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
    return """
      app: \(version) (\(build))
      iOS: \(ProcessInfo.processInfo.operatingSystemVersionString)
      device: \(model)

      """
  }
}
