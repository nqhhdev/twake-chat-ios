import Foundation
import Testing

@testable import AppShared

struct DiagnosticLogsTests {
  private let root = FileManager.default.temporaryDirectory.appending(
    path: "diagnostic-logs-\(UUID().uuidString)", directoryHint: .isDirectory)
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  private var logs: DiagnosticLogs {
    DiagnosticLogs(directory: root.appending(path: "Logs", directoryHint: .isDirectory))
  }

  private func write(
    _ name: String, _ text: String = "line", age: TimeInterval = 0, in directory: URL? = nil
  ) throws {
    let directory = directory ?? logs.directory
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appending(path: name)
    try Data(text.utf8).write(to: url)
    try FileManager.default.setAttributes(
      [.modificationDate: now.addingTimeInterval(-age)],
      ofItemAtPath: url.path(percentEncoded: false))
  }

  private func names() -> [String] { logs.files().map(\.name).sorted() }

  @Test func sweepRemovesFilesOlderThanSevenDays() throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try write("app.old.log", age: DiagnosticLogs.maxAge + 1)
    try write("app.recent.log", age: DiagnosticLogs.maxAge - 1)
    try write("nse.old.log", age: DiagnosticLogs.maxAge + 1)

    logs.sweep(now: now)

    #expect(names() == ["app.recent.log"])
  }

  @Test func sweepRemovesTheOldestFilesOverTheCapButNotTheOneBeingWritten() throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try write("app.1.log", "aaaa", age: 40)
    try write("nse.1.log", "bbbb", age: 30)
    try write("app.2.log", "cccc", age: 20)
    try write("app.3.log", "dddd", age: 10)

    logs.sweep(now: now, maxBytes: 8)

    #expect(names() == ["app.3.log", "nse.1.log"])
  }

  @Test func theCapsOfTheWritersStayWithinTheTotal() {
    #expect(LogSource.allCases.map(\.maxBytes).reduce(0, +) == DiagnosticLogs.maxBytes)
  }

  @Test func removeAllLeavesNoLog() throws {
    defer { try? FileManager.default.removeItem(at: root) }
    #expect(logs.prepare())
    try write("app.1.log")

    logs.removeAll()

    #expect(names().isEmpty)
  }

  @Test func theBundleHoldsOnlyTheLogsTheDescriptionAndTheVersions() throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let head = "2026-12-26T10:00:00.000001Z  INFO matrix_sdk::client: "
    try write("app.1.log", head + "name=\"Alice Martin\" room=\"!a:example.org\"\nsecond line")
    try write("session.sqlite3", "secret-store")
    try write("notes.txt", "secret-note")
    try write("keys.log", "secret-key", in: root.appending(path: "store"))
    try write("nested.log", "secret-nested", in: logs.directory.appending(path: "folder.log"))
    try FileManager.default.createSymbolicLink(
      at: logs.directory.appending(path: "link.log"),
      withDestinationURL: root.appending(path: "store/keys.log"))
    let bundle = ProblemReportBundle(logs: logs, root: root.appending(path: "report"))

    let staged = try bundle.stage(description: "broken", versions: "app 1", includeLogs: true)

    let paths = try FileManager.default.subpathsOfDirectory(
      atPath: staged.path(percentEncoded: false)
    ).sorted()
    #expect(paths == ["Logs", "Logs/app.1.log", "description.txt", "versions.txt"])
    let copied = try String(contentsOf: staged.appending(path: "Logs/app.1.log"), encoding: .utf8)
    #expect(copied == head + "name=\"…\" room=\"!a:example.org\"\n")
  }

  @Test func theBundleWithoutLogsHasNone() throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try write("app.1.log")
    let bundle = ProblemReportBundle(logs: logs, root: root.appending(path: "report"))

    let staged = try bundle.stage(description: "broken", versions: "app 1", includeLogs: false)

    let paths = try FileManager.default.subpathsOfDirectory(
      atPath: staged.path(percentEncoded: false)
    ).sorted()
    #expect(paths == ["description.txt", "versions.txt"])
  }

  @Test func theZipIsBuiltAndDiscarded() throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try write("app.1.log")
    let bundle = ProblemReportBundle(logs: logs, root: root.appending(path: "report"))

    let archive = try bundle.make(description: "broken", versions: "app 1", includeLogs: true)

    let data = try Data(contentsOf: archive)
    #expect(data.starts(with: Data("PK".utf8)))
    #expect(data.range(of: Data("Logs/app.1.log".utf8)) != nil)
    bundle.discard()
    #expect(!FileManager.default.fileExists(atPath: bundle.root.path(percentEncoded: false)))
  }
}
