import Foundation

public struct ProblemReportBundle: Sendable {
  public static let folderName = "twake-chat-report"

  public let logs: DiagnosticLogs
  public let root: URL

  public init(
    logs: DiagnosticLogs,
    root: URL = FileManager.default.temporaryDirectory.appending(
      path: "problem-report", directoryHint: .isDirectory)
  ) {
    self.logs = logs
    self.root = root
  }

  public func make(description: String, versions: String, includeLogs: Bool) throws -> URL {
    discard()
    let staged = try stage(description: description, versions: versions, includeLogs: includeLogs)
    let archive = root.appending(path: Self.folderName + ".zip", directoryHint: .notDirectory)
    var coordinationError: NSError?
    var copyError: (any Error)?
    NSFileCoordinator().coordinate(
      readingItemAt: staged, options: .forUploading, error: &coordinationError
    ) { zipped in
      do {
        try FileManager.default.copyItem(at: zipped, to: archive)
      } catch {
        copyError = error
      }
    }
    try? FileManager.default.removeItem(at: staged)
    if let error = coordinationError ?? copyError { throw error }
    return archive
  }

  func stage(description: String, versions: String, includeLogs: Bool) throws -> URL {
    let staged = root.appending(path: Self.folderName, directoryHint: .isDirectory)
    let logsFolder = staged.appending(path: "Logs", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
    try Data(description.utf8).write(to: staged.appending(path: "description.txt"))
    try Data(versions.utf8).write(to: staged.appending(path: "versions.txt"))
    guard includeLogs else { return staged }
    try FileManager.default.createDirectory(at: logsFolder, withIntermediateDirectories: true)
    for file in logs.files() {
      try copyRedacted(file.url, to: logsFolder.appending(path: file.name))
    }
    return staged
  }

  public func discard() {
    try? FileManager.default.removeItem(at: root)
  }

  private func copyRedacted(_ source: URL, to destination: URL) throws {
    guard let data = try? Data(contentsOf: source, options: .mappedIfSafe) else { return }
    try Data().write(to: destination)
    let handle = try FileHandle(forWritingTo: destination)
    defer { try? handle.close() }
    var pending = Data()
    for line in data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false) {
      let text = String(decoding: line, as: UTF8.self)
      pending.append(contentsOf: LogRedactor.redact(text[...]).utf8)
      pending.append(UInt8(ascii: "\n"))
      if pending.count > 256 * 1024 {
        try handle.write(contentsOf: pending)
        pending.removeAll(keepingCapacity: true)
      }
    }
    try handle.write(contentsOf: pending)
  }
}
