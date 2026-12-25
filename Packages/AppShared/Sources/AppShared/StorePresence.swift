import Foundation

public enum StorePresence: Sendable, Equatable {
  case present
  case missing
  case unreadable

  public static func of(_ storeDirectory: URL) -> StorePresence {
    let data = storeDirectory.appending(path: "data", directoryHint: .isDirectory)
    do {
      let files = try FileManager.default.contentsOfDirectory(
        atPath: data.path(percentEncoded: false))
      return files.isEmpty ? .missing : .present
    } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
      return .missing
    } catch {
      return .unreadable
    }
  }
}
