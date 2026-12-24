import AppShared
import Domain
import Foundation
import Testing
import os

@testable import MatrixData

private final class CountedThumbnails: MediaFiles, Sendable {
  private let count = OSAllocatedUnfairLock(initialState: 0)

  var asked: Int { count.withLock { $0 } }

  func getMediaThumbnail(source: String, width: Int, height: Int) async throws -> Data {
    count.withLock { $0 += 1 }
    return Data([1])
  }

  func getMediaContent(source: String) async throws -> Data { Data() }

  func getMediaFile(
    source: String, filename: String?, mimeType: String, useCache: Bool, tempDir: String?
  ) async throws -> DownloadedMedia {
    throw MediaError.downloadFailed
  }
}

struct MediaMemoryWarningTests {
  @Test func aMemoryWarningDropsTheThumbnails() async throws {
    let center = NotificationCenter()
    let files = CountedThumbnails()
    let media = MediaProxy(files: files, notifications: center)
    let picture = MediaReference(source: "mxc://example.org/a", mimeType: "image/jpeg")
    _ = try await media.thumbnail(picture, width: 96, height: 96)
    _ = try await media.thumbnail(picture, width: 96, height: 96)
    #expect(files.asked == 1)

    center.post(name: MemoryWarnings.name, object: nil)

    _ = try await media.thumbnail(picture, width: 96, height: 96)
    #expect(files.asked == 2)
  }
}
