import Domain
import Foundation
import Testing
import UIKit

@testable import MatrixData

private final class RefusingThumbnails: MediaFiles, @unchecked Sendable {
  private let lock = NSLock()
  private var asked: [Int] = []
  private var downloads = 0
  private let thumbnail: Data?
  private let original: Data?

  init(thumbnail: Data? = nil, original: Data? = Data()) {
    self.thumbnail = thumbnail
    self.original = original
  }

  var requestedWidths: [Int] { lock.withLock { asked } }
  var originalDownloads: Int { lock.withLock { downloads } }

  func getMediaContent(source: String) async throws -> Data {
    lock.withLock { downloads += 1 }
    guard let original else { throw CancellationError() }
    return original
  }

  func getMediaThumbnail(source: String, width: Int, height: Int) async throws -> Data {
    lock.withLock { asked.append(width) }
    guard let thumbnail else { throw CancellationError() }
    return thumbnail
  }

  func getMediaFile(
    source: String, filename: String?, mimeType: String, useCache: Bool, tempDir: String?
  ) async throws -> DownloadedMedia {
    throw CancellationError()
  }
}

struct MediaAvatarThumbnailTests {
  private let avatar = MediaReference(source: "mxc://example.org/a", mimeType: "image/*")

  @Test func everySmallSquareSizeIsFetchedOnce() async throws {
    let files = RefusingThumbnails(thumbnail: Data("picture".utf8))
    let media = MediaProxy(files: files)
    for side in [96, 112, 192] {
      _ = try await media.thumbnail(avatar, width: side, height: side)
    }
    #expect(files.requestedWidths == [MediaProxy.avatarSide])
  }

  @Test func anOriginalAboveTheCapIsRefused() async {
    let files = RefusingThumbnails(
      original: Data(count: MediaProxy.avatarFallbackLimit + 1))
    let media = MediaProxy(files: files)
    await #expect(throws: MediaError.downloadFailed) {
      _ = try await media.thumbnail(avatar, width: 96, height: 96)
    }
  }

  @Test func anOriginalUnderTheCapIsShown() async throws {
    let original = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40))
      .jpegData(withCompressionQuality: 0.8) { context in
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
      }
    let media = MediaProxy(files: RefusingThumbnails(original: original))
    let shown = try await media.thumbnail(avatar, width: 96, height: 96)
    #expect(UIImage(data: shown) != nil)
  }

  @Test func aRefusedOriginalIsNotAskedForAgain() async {
    let files = RefusingThumbnails(
      original: Data(count: MediaProxy.avatarFallbackLimit + 1))
    let media = MediaProxy(files: files)
    for _ in 0..<2 {
      await #expect(throws: MediaError.downloadFailed) {
        _ = try await media.thumbnail(avatar, width: 96, height: 96)
      }
    }
    #expect(files.requestedWidths.count == 1)
    #expect(files.originalDownloads == 1)
  }

  @Test func aFailedDownloadIsAskedForAgain() async {
    let files = RefusingThumbnails(original: nil)
    let media = MediaProxy(files: files)
    for _ in 0..<2 {
      await #expect(throws: MediaError.downloadFailed) {
        _ = try await media.thumbnail(avatar, width: 96, height: 96)
      }
    }
    #expect(files.requestedWidths.count == 2)
    #expect(files.originalDownloads == 2)
  }

  @Test func anOriginalDeclaredAboveTheCapIsNotDownloaded() async {
    let files = RefusingThumbnails()
    let media = MediaProxy(files: files)
    let large = MediaReference(
      source: "mxc://example.org/b", mimeType: "image/png",
      size: MediaProxy.avatarFallbackLimit + 1)
    await #expect(throws: MediaError.downloadFailed) {
      _ = try await media.thumbnail(large, width: 96, height: 96)
    }
    #expect(files.originalDownloads == 0)
  }
}
