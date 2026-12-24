import Domain
import Foundation
import Testing
import UIKit
import os

@testable import MatrixData

private final class GatedThumbnails: MediaFiles, @unchecked Sendable {
  private struct State {
    var thumbnails: [String] = []
    var contents = 0
    var isOpen = false
    var waiting: [CheckedContinuation<Void, Never>] = []
  }

  private let state = OSAllocatedUnfairLock(uncheckedState: State())
  let original: Data?

  init(original: Data? = nil) { self.original = original }

  var thumbnails: [String] { state.withLockUnchecked { $0.thumbnails } }
  var contents: Int { state.withLockUnchecked { $0.contents } }

  func open() {
    let waiting = state.withLockUnchecked { state in
      state.isOpen = true
      defer { state.waiting = [] }
      return state.waiting
    }
    for waiter in waiting { waiter.resume() }
  }

  private func gate() async {
    await withCheckedContinuation { continuation in
      let isOpen = state.withLockUnchecked { state in
        if !state.isOpen { state.waiting.append(continuation) }
        return state.isOpen
      }
      if isOpen { continuation.resume() }
    }
  }

  func getMediaThumbnail(source: String, width: Int, height: Int) async throws -> Data {
    state.withLockUnchecked { $0.thumbnails.append(source) }
    if original != nil { throw MediaError.downloadFailed }
    await gate()
    return Data([1])
  }

  func getMediaContent(source: String) async throws -> Data {
    state.withLockUnchecked { $0.contents += 1 }
    await gate()
    return original ?? Data()
  }

  func getMediaFile(
    source: String, filename: String?, mimeType: String, useCache: Bool, tempDir: String?
  ) async throws -> DownloadedMedia {
    throw MediaError.downloadFailed
  }
}

struct MediaThumbnailCancelTests {
  private func until(_ condition: () async -> Bool) async {
    for _ in 0..<5_000 {
      if await condition() { return }
      try? await Task.sleep(for: .milliseconds(1))
    }
    Issue.record("the condition was never met")
  }

  private func load(_ source: String, from proxy: MediaProxy) -> Task<Data, any Error> {
    Task {
      try await proxy.thumbnail(
        MediaReference(source: source, mimeType: "image/jpeg"), width: 100, height: 100)
    }
  }

  @Test func aLoadCancelledWhileItWaitsForItsTurnDownloadsNothing() async throws {
    let files = GatedThumbnails()
    let proxy = MediaProxy(files: files)
    let first = load("mxc://example.org/a", from: proxy)
    let second = load("mxc://example.org/b", from: proxy)
    await until { files.thumbnails.count == 2 }
    let third = load("mxc://example.org/c", from: proxy)
    await until { await proxy.queuedThumbnails == 1 }
    third.cancel()
    files.open()
    _ = try await first.value
    _ = try await second.value
    await #expect(throws: MediaError.downloadFailed) { try await third.value }
    #expect(files.thumbnails.count == 2)
  }

  @Test func aLoadCancelledWhileItFetchesTheOriginalDoesNotDownsampleIt() async {
    let original = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40))
      .jpegData(withCompressionQuality: 0.8) { context in
        UIColor.red.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
      }
    let files = GatedThumbnails(original: original)
    let proxy = MediaProxy(files: files)
    let row = load("mxc://example.org/a", from: proxy)
    await until { files.contents == 1 }
    row.cancel()
    files.open()
    await #expect(throws: MediaError.downloadFailed) { try await row.value }
  }
}
