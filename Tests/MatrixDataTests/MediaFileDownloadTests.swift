import Domain
import Foundation
import os
import Testing

@testable import MatrixData

private final class RecordingMediaFiles: MediaFiles, @unchecked Sendable {
  private let state = OSAllocatedUnfairLock(initialState: (content: 0, files: [(Bool, String)]()))

  var contentCalls: Int { state.withLock { $0.content } }
  var fileCalls: [(useCache: Bool, mimeType: String)] {
    state.withLock { $0.files.map { (useCache: $0.0, mimeType: $0.1) } }
  }

  func getMediaContent(source: String) async throws -> Data {
    state.withLock { $0.content += 1 }
    return Data()
  }

  func getMediaFile(
    source: String, filename: String?, mimeType: String, useCache: Bool, tempDir: String?
  ) async throws -> DownloadedMedia {
    state.withLock { $0.files.append((useCache, mimeType)) }
    return DownloadedMedia(url: URL(fileURLWithPath: "/tmp/\(filename ?? "file")"))
  }
}

struct MediaFileDownloadTests {
  @Test func fileUsesGetMediaFileAndNeverGetMediaContent() async throws {
    let files = RecordingMediaFiles()
    let proxy = MediaProxy(files: files)
    let video = MediaReference(
      source: "mxc://example.org/video", mimeType: "video/mp4", size: 400_000_000)
    _ = try await proxy.file(video, filename: "clip")
    let document = MediaReference(
      source: "mxc://example.org/file", mimeType: "application/pdf", size: MediaProxy.cachedMediaLimit
    )
    _ = try await proxy.file(document, filename: "notes")
    let larger = MediaReference(
      source: "mxc://example.org/big", mimeType: "application/zip",
      size: MediaProxy.cachedMediaLimit + 1)
    _ = try await proxy.file(larger, filename: "archive")
    #expect(files.contentCalls == 0)
    #expect(files.fileCalls.map(\.useCache) == [false, true, false])
    #expect(files.fileCalls.map(\.mimeType) == ["video/mp4", "application/pdf", "application/zip"])
  }
}
