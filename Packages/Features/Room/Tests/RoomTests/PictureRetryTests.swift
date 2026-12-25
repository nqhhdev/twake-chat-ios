import Domain
import DomainTestSupport
import Foundation
import SwiftUI
import Synchronization
import Testing
import UIKit

@testable import DesignSystem
@testable import Room

private final class FlakyMedia: MediaRepository, Sendable {
  private let asked = Mutex(0)
  private let failures: Int
  private let picture: Data
  private let beforeAnswer: @Sendable (Int) async -> Void
  let outgoingDirectory = OutgoingFiles.directory(for: "test-retry")

  init(
    failures: Int, picture: Data,
    beforeAnswer: @escaping @Sendable (Int) async -> Void = { _ in }
  ) {
    self.failures = failures
    self.picture = picture
    self.beforeAnswer = beforeAnswer
  }

  var calls: Int { asked.withLock { $0 } }

  func thumbnail(_ media: MediaReference, width: Int, height: Int) async throws(MediaError) -> Data
  {
    let call = asked.withLock { count in
      count += 1
      return count
    }
    await beforeAnswer(call)
    guard call > failures else { throw .downloadFailed }
    return picture
  }

  func content(_ media: MediaReference) async throws(MediaError) -> Data {
    try await thumbnail(media, width: 0, height: 0)
  }

  func file(_ media: MediaReference, filename: String) async throws(MediaError) -> DownloadedMedia {
    throw .downloadFailed
  }
}

private struct RetryHost: View {
  let box: PictureRetryHolder
  let repository: any MediaRepository
  let images: DecodedImageCache

  var body: some View {
    RemoteImage(
      media: MediaReference(source: "flaky"), size: CGSize(width: 100, height: 100),
      repository: repository, images: images,
      retry: Binding(get: { box.retry }, set: { box.retry = $0 })
    )
    .frame(width: 100, height: 100)
  }
}

@MainActor
struct PictureRetryTests {
  private let cache = DecodedImageCache(notifications: NotificationCenter())
  private let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 100, height: 100))

  private func picture() -> Data {
    UIGraphicsImageRenderer(size: CGSize(width: 10, height: 10))
      .jpegData(withCompressionQuality: 1) { context in
        UIColor.red.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
      }
  }

  private func show(_ box: PictureRetryHolder, _ media: FlakyMedia) {
    window.rootViewController = UIHostingController(
      rootView: RetryHost(box: box, repository: media, images: cache))
    window.makeKeyAndVisible()
  }

  private func pixels(
    _ scheme: ColorScheme, badge: Bool,
    on background: AnyShapeStyle = AnyShapeStyle(SysColors.surface)
  ) -> Data? {
    let renderer = ImageRenderer(
      content: ZStack {
        Rectangle().fill(background)
        if badge { RetryPictureBadge() }
      }
      .frame(width: 160, height: 100)
      .environment(\.colorScheme, scheme))
    renderer.scale = 1
    return renderer.cgImage?.dataProvider?.data as Data?
  }

  @Test(arguments: [ColorScheme.light, .dark])
  func aFailedPictureDrawsItsRetryBadge(scheme: ColorScheme) throws {
    let failed = try #require(pixels(scheme, badge: true))
    #expect(failed != pixels(scheme, badge: false))
  }

  @Test func aFailedPictureIsDrawnDifferentlyInDarkMode() throws {
    let grey = AnyShapeStyle(Color(white: 0.5))
    #expect(pixels(.light, badge: false, on: grey) == pixels(.dark, badge: false, on: grey))
    let light = try #require(pixels(.light, badge: true, on: grey))
    #expect(light != pixels(.dark, badge: true, on: grey))
  }

  @Test func onlyALoadedOrFirstLoadingPictureOpens() {
    var retry = PictureRetry()
    #expect(retry.tap() == .open)
    retry.finished(isShown: true)
    #expect(retry.tap() == .open)
    #expect(retry.attempt == 0)
  }

  @Test func aTapOnAFailedPictureRetriesAndATapWhileItLoadsDoesNothing() {
    var retry = PictureRetry()
    retry.finished(isShown: false)
    #expect(retry.hasFailed)
    #expect(retry.tap() == .retry)
    #expect(retry.tap() == .ignore)
    #expect(retry.attempt == 1)
    retry.finished(isShown: false)
    #expect(retry.tap() == .retry)
    #expect(retry.attempt == 2)
  }

  @Test func aFailedPictureLoadsAgainWhenTapped() async {
    let gate = AsyncStream.makeStream(of: Void.self)
    let media = FlakyMedia(failures: 1, picture: picture()) { call in
      guard call == 2 else { return }
      for await _ in gate.stream { break }
    }
    let box = PictureRetryHolder()
    show(box, media)
    defer { window.isHidden = true }
    await waitUntil { box.retry.phase == .failed }
    #expect(media.calls == 1)

    #expect(box.retry.tap() == .retry)
    await waitUntil { media.calls == 2 }
    #expect(box.retry.tap() == .ignore)

    gate.continuation.yield()
    await waitUntil { box.retry.phase == .loaded }
    #expect(media.calls == 2)
    #expect(box.retry.tap() == .open)
  }

  @Test func aPictureGoneForGoodFailsAgainAndWaitsForTheNextTap() async {
    let media = FlakyMedia(failures: .max, picture: picture())
    let box = PictureRetryHolder()
    show(box, media)
    defer { window.isHidden = true }
    await waitUntil { box.retry.phase == .failed }

    #expect(box.retry.tap() == .retry)
    await waitUntil { media.calls == 2 && box.retry.phase == .failed }
    #expect(box.retry.attempt == 1)
  }

  @Test func theViewerPageLoadsAgainWhenTapped() async {
    let media = FlakyMedia(failures: 1, picture: picture())
    let box = PictureRetryHolder()
    var loaded = 0
    window.rootViewController = UIHostingController(
      rootView: ZoomablePicture(
        media: MediaReference(source: "flaky"), repository: media, load: true,
        memoryGeneration: 0, retries: box
      ) { _ in loaded += 1 })
    window.makeKeyAndVisible()
    defer { window.isHidden = true }
    await waitUntil(within: .seconds(30)) { box.retry.hasFailed }

    #expect(box.retry.tap() == .retry)
    await waitUntil(within: .seconds(30)) { loaded == 1 }
    #expect(media.calls == 2)
    #expect(box.retry.phase == .loaded)
  }
}
