import AppShared
import Domain
import Foundation
import UIKit

struct ProblemReportService: ProblemReporting {
  let logs: DiagnosticLogs
  var bundle: ProblemReportBundle { ProblemReportBundle(logs: logs) }

  static func inAppGroup() -> ProblemReportService? {
    DiagnosticLogs.inAppGroup().map(ProblemReportService.init(logs:))
  }

  static func cleanUpAtLaunch(logs: DiagnosticLogs? = .inAppGroup()) {
    guard let logs else { return }
    Task.detached(priority: .utility) {
      ProblemReportBundle(logs: logs).discard()
      logs.sweep()
    }
  }

  @concurrent func logFiles() async -> [ProblemLogFile] {
    logs.sweep()
    return logs.files().map { ProblemLogFile(name: $0.name, size: $0.size) }
  }

  @concurrent func makeReport(description: String, includeLogs: Bool) async throws -> URL {
    try bundle.make(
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
