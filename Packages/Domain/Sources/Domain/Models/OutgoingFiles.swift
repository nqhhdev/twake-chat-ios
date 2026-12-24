import Foundation

public enum OutgoingFiles {
  public static var directory: URL {
    FileManager.default.temporaryDirectory.appending(
      path: "twake-chat/outgoing", directoryHint: .isDirectory)
  }

  public static func directory(for account: String) -> URL {
    directory.appending(path: account, directoryHint: .isDirectory)
  }

  public static let stagingName = "staging"

  public static var stagingDirectory: URL { directory(for: stagingName) }

  public struct Closed: Error {}

  private final class Closures: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: Set<String> = []

    func withLock<T>(_ body: (inout Set<String>) throws -> T) rethrows -> T {
      try lock.withLock { try body(&paths) }
    }
  }

  private static let closed = Closures()

  public static func open(_ account: URL) {
    closed.withLock { _ = $0.remove(account.standardizedFileURL.path) }
  }

  public static func close(_ account: URL, staging: URL = stagingDirectory) {
    closed.withLock {
      $0.insert(account.standardizedFileURL.path)
      try? FileManager.default.removeItem(at: account)
      try? FileManager.default.removeItem(at: staging)
    }
  }

  public static func newFolder(in account: URL) throws -> URL {
    try closed.withLock {
      guard !$0.contains(account.standardizedFileURL.path) else { throw Closed() }
      return try createFolder(in: account)
    }
  }

  private static func createFolder(in account: URL) throws -> URL {
    let folder = account.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: protection)
    return folder
  }

  public static func protect(_ file: URL) {
    try? FileManager.default.setAttributes(
      protection, ofItemAtPath: file.path(percentEncoded: false))
  }

  public static var protection: [FileAttributeKey: Any] {
    [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
  }
}
