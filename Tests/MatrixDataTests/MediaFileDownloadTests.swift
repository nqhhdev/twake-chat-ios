import AppShared
import Domain
import Foundation
import Testing
import os

@testable import MatrixData

private final class RecordingMediaFiles: MediaFiles, @unchecked Sendable {
  private let state = OSAllocatedUnfairLock(
    initialState: (content: 0, files: [(Bool, String)](), dirs: [String?]()))

  var contentCalls: Int { state.withLock { $0.content } }
  var fileCalls: [(useCache: Bool, mimeType: String)] {
    state.withLock { $0.files.map { (useCache: $0.0, mimeType: $0.1) } }
  }
  var tempDirs: [String?] { state.withLock { $0.dirs } }

  func getMediaContent(source: String) async throws -> Data {
    state.withLock { $0.content += 1 }
    return Data()
  }

  func getMediaThumbnail(source: String, width: Int, height: Int) async throws -> Data { Data() }

  func getMediaFile(
    source: String, filename: String?, mimeType: String, useCache: Bool, tempDir: String?
  ) async throws -> DownloadedMedia {
    state.withLock {
      $0.files.append((useCache, mimeType))
      $0.dirs.append(tempDir)
    }
    guard let tempDir else {
      return DownloadedMedia(url: URL(fileURLWithPath: "/tmp/\(filename ?? "file")"))
    }
    let url = URL(fileURLWithPath: tempDir).appending(path: filename ?? "file")
    try Data("decrypted".utf8).write(to: url)
    return DownloadedMedia(url: url)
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
      source: "mxc://example.org/file", mimeType: "application/pdf",
      size: MediaProxy.cachedMediaLimit)
    _ = try await proxy.file(document, filename: "notes")
    let larger = MediaReference(
      source: "mxc://example.org/big", mimeType: "application/zip",
      size: MediaProxy.cachedMediaLimit + 1)
    _ = try await proxy.file(larger, filename: "archive")
    #expect(files.contentCalls == 0)
    #expect(files.fileCalls.map(\.useCache) == [false, true, false])
    #expect(files.fileCalls.map(\.mimeType) == ["video/mp4", "application/pdf", "application/zip"])
    let slot = TemporaryFiles().directory(for: "session").path(percentEncoded: false)
    #expect(files.tempDirs.allSatisfy { $0?.hasPrefix(slot) == true })
  }

  @Test func onlyAFileTheSDKCachedCountsAsOnTheDevice() async throws {
    let proxy = MediaProxy(files: RecordingMediaFiles())
    let voice = MediaReference(source: "mxc://example.org/voice", size: 40_000)
    let unsized = MediaReference(source: "mxc://example.org/unsized")
    #expect(await !proxy.hasFile(voice))

    _ = try await proxy.file(voice, filename: "audio")
    _ = try await proxy.file(unsized, filename: "audio")

    #expect(await proxy.hasFile(voice))
    #expect(await !proxy.hasFile(unsized))
  }

  @Test func aDecryptedFileLivesUnderTheAccountAndDiscardRemovesIt() async throws {
    let root = FileManager.default.temporaryDirectory.appending(
      path: "MediaFileDownloadTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let temporaryFiles = TemporaryFiles(root: root)
    let files = RecordingMediaFiles()
    let proxy = MediaProxy(
      files: files, accountId: { "@alice:example.org" }, temporaryFiles: temporaryFiles)
    let media = try await proxy.file(
      MediaReference(source: "mxc://example.org/pic", mimeType: "image/jpeg", size: 12),
      filename: "pic")
    let folder = try #require(files.tempDirs.first ?? nil)
    let account = temporaryFiles.directory(for: "@alice:example.org").path(percentEncoded: false)
    #expect(folder.hasPrefix(account))
    #expect(FileManager.default.fileExists(atPath: media.url.path(percentEncoded: false)))
    media.discard()
    #expect(!FileManager.default.fileExists(atPath: media.url.path(percentEncoded: false)))
    #expect(!FileManager.default.fileExists(atPath: folder))
  }
}
