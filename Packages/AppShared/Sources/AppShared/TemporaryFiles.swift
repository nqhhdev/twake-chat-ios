import Foundation

public struct TemporaryFiles: Sendable {
  public static let maxAge: TimeInterval = 60 * 60 * 24
  public static let outgoingSlot = "outgoing"

  public let root: URL

  public init(
    root: URL = FileManager.default.temporaryDirectory.appending(
      path: "twake-chat", directoryHint: .isDirectory)
  ) {
    self.root = root
  }

  public func directory(for slot: String) -> URL {
    root.appending(path: slot, directoryHint: .isDirectory)
  }

  public func file(slot: String, name: String) throws -> URL {
    let directory = directory(for: slot)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory.appending(path: name, directoryHint: .notDirectory)
  }

  public func removeAll(for slot: String) throws {
    try remove(slot: Self.outgoingSlot)
    try remove(slot: slot)
  }

  private func remove(slot: String) throws {
    let directory = directory(for: slot)
    if FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) {
      try FileManager.default.removeItem(at: directory)
    }
  }

  public func sweep(knownSlots: Set<String>, now: Date = Date(), maxAge: TimeInterval = maxAge)
    throws
  {
    guard FileManager.default.fileExists(atPath: root.path(percentEncoded: false)) else { return }
    let contents = try FileManager.default.contentsOfDirectory(
      at: root, includingPropertiesForKeys: [.contentModificationDateKey],
      options: [.skipsHiddenFiles])
    for url in contents {
      let slot = url.lastPathComponent
      if !knownSlots.contains(slot) {
        try? FileManager.default.removeItem(at: url)
        continue
      }
      let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
      if let modified = values?.contentModificationDate,
        now.timeIntervalSince(modified) > maxAge
      {
        try? FileManager.default.removeItem(at: url)
      }
    }
  }
}
