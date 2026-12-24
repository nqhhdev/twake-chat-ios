import Foundation

public enum OutgoingFiles {
  public static var directory: URL {
    FileManager.default.temporaryDirectory.appending(
      path: "twake-chat/outgoing", directoryHint: .isDirectory)
  }

  public static func directory(for account: String) -> URL {
    directory.appending(path: account, directoryHint: .isDirectory)
  }

  public static func newFolder(in account: URL) throws -> URL {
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
