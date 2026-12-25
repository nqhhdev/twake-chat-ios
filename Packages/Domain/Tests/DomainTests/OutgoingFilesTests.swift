import Domain
import Foundation
import Testing

struct OutgoingFilesTests {
  private final class LateWriter: NSObject, FileManagerDelegate {
    let late: URL

    init(late: URL) {
      self.late = late
    }

    func fileManager(_ fileManager: FileManager, shouldRemoveItemAt url: URL) -> Bool {
      if url.lastPathComponent == "partial.mp4" { try? Data([1]).write(to: late) }
      return true
    }
  }

  private let root = FileManager.default.temporaryDirectory.appending(
    path: "outgoing-\(UUID().uuidString)", directoryHint: .isDirectory)

  private func exporting() throws -> (folder: URL, files: FileManager, writer: LateWriter) {
    let folder = try OutgoingFiles.newFolder(
      in: root.appending(path: "account", directoryHint: .isDirectory))
    try Data([1]).write(to: folder.appending(path: "partial.mp4"))
    let writer = LateWriter(late: folder.appending(path: "late.mp4"))
    let files = FileManager()
    files.delegate = writer
    return (folder, files, writer)
  }

  private func leftovers(in directory: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))
  }

  @Test func aFileWrittenWhileItsFolderIsDiscardedDoesNotStay() throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let export = try exporting()

    withExtendedLifetime(export.writer) {
      OutgoingFiles.discard(export.folder, using: export.files)
    }

    #expect(try leftovers(in: export.folder.deletingLastPathComponent()).isEmpty)
  }

  @Test func aFileWrittenWhileAnAccountIsClosedDoesNotStay() throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let export = try exporting()

    withExtendedLifetime(export.writer) {
      OutgoingFiles.close(
        export.folder.deletingLastPathComponent(),
        staging: root.appending(path: "staging", directoryHint: .isDirectory),
        using: export.files)
    }

    #expect(try leftovers(in: root).isEmpty)
  }
}
