import Foundation

public enum OutgoingFiles {
  public static var directory: URL {
    FileManager.default.temporaryDirectory.appending(
      path: "twake-chat/outgoing", directoryHint: .isDirectory)
  }
}
