import Foundation
import os

public enum ScratchStores {
  static let prefix = "twake-chat-sign-out-"
  private static let inUse = OSAllocatedUnfairLock(initialState: Set<String>())

  static func claim() -> URL {
    let name = prefix + UUID().uuidString
    inUse.withLock { _ = $0.insert(name) }
    return FileManager.default.temporaryDirectory.appending(
      path: name, directoryHint: .isDirectory)
  }

  static func release(_ scratch: URL) {
    try? FileManager.default.removeItem(at: scratch)
    inUse.withLock { _ = $0.remove(scratch.lastPathComponent) }
  }

  public static func sweep(in directory: URL = FileManager.default.temporaryDirectory) {
    let names =
      (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)))
      ?? []
    let claimed = inUse.withLock { $0 }
    for name in names where name.hasPrefix(prefix) && !claimed.contains(name) {
      try? FileManager.default.removeItem(at: directory.appending(path: name))
    }
  }
}
