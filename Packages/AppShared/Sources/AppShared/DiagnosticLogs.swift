import Foundation

public enum LogSource: String, CaseIterable, Sendable {
  case app
  case notificationExtension = "nse"

  public var maxBytes: Int {
    switch self {
    case .app: 38 * 1024 * 1024
    case .notificationExtension: 12 * 1024 * 1024
    }
  }
}

public struct DiagnosticLogs: Sendable {
  public struct File: Sendable, Equatable {
    public let url: URL
    public let size: Int
    public let modified: Date

    public var name: String { url.lastPathComponent }
  }

  public static let maxBytes = 50 * 1024 * 1024
  public static let maxAge: TimeInterval = 7 * 24 * 60 * 60

  public let directory: URL

  public init(directory: URL) {
    self.directory = directory
  }

  public static func inAppGroup(_ group: AppGroupContainer = AppGroupContainer()) -> DiagnosticLogs?
  {
    group.containerURL().map {
      DiagnosticLogs(directory: $0.appending(path: "Logs", directoryHint: .isDirectory))
    }
  }

  public func prepare() -> Bool {
    let manager = FileManager.default
    do {
      try manager.createDirectory(at: directory, withIntermediateDirectories: true)
      #if os(iOS)
        try? manager.setAttributes(
          [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
          ofItemAtPath: directory.path(percentEncoded: false))
      #endif
      BackupExclusion.exclude(directory)
      let probe = directory.appending(path: ".probe-\(UUID().uuidString)")
      try Data().write(to: probe)
      try? manager.removeItem(at: probe)
      return true
    } catch {
      return false
    }
  }

  public func files() -> [File] {
    let keys: Set<URLResourceKey> = [
      .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey,
    ]
    let contents =
      (try? FileManager.default.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? []
    return contents.compactMap { url -> File? in
      var url = url
      url.removeAllCachedResourceValues()
      guard url.pathExtension == "log", let values = try? url.resourceValues(forKeys: keys),
        values.isSymbolicLink != true, values.isRegularFile == true
      else { return nil }
      return File(
        url: url, size: values.fileSize ?? 0,
        modified: values.contentModificationDate ?? .distantPast)
    }
    .sorted { ($0.modified, $0.name) < ($1.modified, $1.name) }
  }

  public func sweep(
    now: Date = Date(), maxBytes: Int = maxBytes, maxAge: TimeInterval = maxAge
  ) {
    var kept: [File] = []
    for file in files() {
      if now.timeIntervalSince(file.modified) > maxAge {
        remove(file)
      } else {
        kept.append(file)
      }
    }
    let inUse = Set(
      LogSource.allCases.compactMap { source in
        kept.last { $0.name.hasPrefix(source.rawValue + ".") }?.url
      })
    var total = kept.reduce(0) { $0 + $1.size }
    for file in kept where total > maxBytes && !inUse.contains(file.url) {
      remove(file)
      total -= file.size
    }
  }

  public func removeAll() {
    for file in files() { remove(file) }
  }

  private func remove(_ file: File) {
    try? FileManager.default.removeItem(at: file.url)
  }
}
