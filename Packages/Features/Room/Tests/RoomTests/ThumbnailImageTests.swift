import Domain
import Foundation
import RoomTestSupport
import Synchronization
import Testing
import UIKit

@testable import DesignSystem
@testable import Room

private final class Counter: Sendable {
  private let count = Mutex(0)
  private let mainThread = Mutex(false)
  var value: Int { count.withLock { $0 } }
  var ranOnMainThread: Bool { mainThread.withLock { $0 } }

  func add() {
    count.withLock { $0 += 1 }
    if Thread.isMainThread { mainThread.withLock { $0 = true } }
  }
}

private final class GatedMedia: MediaRepository, Sendable {
  private struct State {
    var isOpen = true
    var requests = 0
    var waiting: [CheckedContinuation<Void, Never>] = []
  }

  private let state = Mutex(State())
  let outgoingDirectory = OutgoingFiles.directory(for: "test-thumbnails")
  var requests: Int { state.withLock { $0.requests } }

  func close() { state.withLock { $0.isOpen = false } }

  func open() {
    let waiting = state.withLock { state in
      state.isOpen = true
      defer { state.waiting = [] }
      return state.waiting
    }
    for waiter in waiting { waiter.resume() }
  }

  func thumbnail(_ media: MediaReference, width: Int, height: Int) async throws(MediaError) -> Data
  {
    await withCheckedContinuation { continuation in
      let isOpen = state.withLock { state in
        state.requests += 1
        if !state.isOpen { state.waiting.append(continuation) }
        return state.isOpen
      }
      if isOpen { continuation.resume() }
    }
    return Data([1])
  }

  func content(_ media: MediaReference) async throws(MediaError) -> Data { throw .downloadFailed }

  func file(_ media: MediaReference, filename: String) async throws(MediaError) -> DownloadedMedia {
    throw .downloadFailed
  }
}

@MainActor
struct ThumbnailImageTests {
  private let cache = DecodedImageCache(notifications: NotificationCenter())
  private let media = GatedMedia()
  private let decodes = Counter()

  private func row(pixels: Int = 300) -> Task<UIImage?, Never> {
    let decodes = decodes
    let thumbnail = ThumbnailImage(
      media: MediaReference(source: "mxc://example.org/a"), width: pixels, height: pixels,
      maxPixelSize: pixels,
      decode: { _, _ in
        decodes.add()
        return UIImage(systemName: "circle")
      })
    return Task { [cache, media] in
      await cache.load(source: thumbnail.media.source, pixels: pixels) {
        await thumbnail.load(from: media)
      }
    }
  }

  private func until(_ condition: () -> Bool) async {
    for _ in 0..<5_000 {
      if condition() { return }
      try? await Task.sleep(for: .milliseconds(1))
    }
    Issue.record("the condition was never met")
  }

  @Test func aRowComingBackNeitherDownloadsNorDecodesAgain() async {
    let first = await row().value
    let second = await row().value
    #expect(first != nil)
    #expect(second === first)
    #expect(media.requests == 1)
    #expect(decodes.value == 1)
    #expect(!decodes.ranOnMainThread)
  }

  @Test func aRowThatLeavesWhileDownloadingDoesNotDecode() async {
    media.close()
    let leaving = row()
    await until { media.requests == 1 }
    leaving.cancel()
    await until { cache.waiters(source: "mxc://example.org/a", pixels: 300) == 0 }
    media.open()
    #expect(await leaving.value == nil)
    let next = await row().value
    #expect(next != nil)
    #expect(media.requests == 2)
    #expect(decodes.value == 1)
  }

  @Test func theOriginalFallsBackToTheThumbnail() async {
    let decodes = decodes
    let thumbnail = ThumbnailImage(
      media: MediaReference(source: "mxc://example.org/a"), width: 30, height: 30,
      maxPixelSize: 30, prefersOriginal: true,
      decode: { _, _ in
        decodes.add()
        return UIImage(systemName: "circle")
      })
    #expect(await thumbnail.load(from: media) != nil)
    #expect(media.requests == 1)
    #expect(decodes.value == 1)
  }
}

@MainActor
struct ForgottenPictureTests {
  private let cache = DecodedImageCache(notifications: NotificationCenter())
  private let repository = FakeTimelineRepository()
  private let viewModel: RoomViewModel

  init() {
    viewModel = RoomViewModel(
      roomId: "!room:example.org", roomName: "Team", repository: repository,
      media: FakeMediaRepository())
    viewModel.images = cache
  }

  private func item(_ id: String, body: TimelineMessage.Body, picture: String?) -> TimelineItem {
    TimelineItem(
      id: id,
      kind: .message(
        TimelineMessage(
          eventId: id, senderId: "@bob:example.org", senderName: "Bob", isOwn: false,
          date: Date(timeIntervalSince1970: 1_700_000_000), body: body,
          media: picture.map { MediaReference(source: $0) })))
  }

  private func show(_ items: [TimelineItem]) async {
    repository.publish(items)
    await until { viewModel.state == .loaded(items) }
  }

  private func until(_ condition: () -> Bool) async {
    for _ in 0..<5_000 {
      if condition() { return }
      try? await Task.sleep(for: .milliseconds(1))
    }
    Issue.record("the condition was never met")
  }

  private func openWithTwoPictures() async -> Task<Void, Never> {
    let task = Task { [viewModel] in await viewModel.start() }
    await until { repository.calls.contains(.open) }
    await show([
      item("$1", body: .image(caption: nil), picture: "one"),
      item("$2", body: .image(caption: nil), picture: "two"),
    ])
    for source in ["one", "two"] {
      cache.store(UIImage(systemName: "circle")!, source: source, pixels: 96)
    }
    return task
  }

  @Test func aRedactedPictureLeavesTheCache() async {
    let task = await openWithTwoPictures()
    await show([
      item("$1", body: .redacted, picture: nil),
      item("$2", body: .image(caption: nil), picture: "two"),
    ])
    #expect(cache.image(source: "one", pixels: 96) == nil)
    #expect(cache.image(source: "two", pixels: 96) != nil)
    repository.finish()
    await task.value
  }

  @Test func aPictureGoneFromTheTimelineLeavesTheCache() async {
    let task = await openWithTwoPictures()
    await show([item("$2", body: .image(caption: nil), picture: "two")])
    #expect(cache.image(source: "one", pixels: 96) == nil)
    #expect(cache.image(source: "two", pixels: 96) != nil)
    repository.finish()
    await task.value
  }

  @Test func blockingASenderEmptiesTheCache() async {
    let task = await openWithTwoPictures()
    guard case .loaded(let items) = viewModel.state, case .message(let message) = items[0].kind
    else {
      Issue.record("expected a message")
      return
    }
    await viewModel.block(message)
    #expect(cache.image(source: "one", pixels: 96) == nil)
    #expect(cache.image(source: "two", pixels: 96) == nil)
    repository.finish()
    await task.value
  }
}
