import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import SwiftUI
import Synchronization
import Testing
import UIKit

@testable import DesignSystem
@testable import Room

private final class NamedMedia: MediaRepository, Sendable {
  private let asked = Mutex<[String]>([])
  private let onContent: @Sendable () async -> Void
  let outgoingDirectory = OutgoingFiles.directory(for: "test-reuse")
  let picture: Data

  init(picture: Data = Data([1]), onContent: @escaping @Sendable () async -> Void = {}) {
    self.picture = picture
    self.onContent = onContent
  }

  var requests: [String] { asked.withLock { $0 } }

  func thumbnail(_ media: MediaReference, width: Int, height: Int) async throws(MediaError) -> Data
  {
    asked.withLock { $0.append(media.source) }
    guard media.source == "red" else { throw .downloadFailed }
    return picture
  }

  func content(_ media: MediaReference) async throws(MediaError) -> Data {
    await onContent()
    return picture
  }

  func file(_ media: MediaReference, filename: String) async throws(MediaError) -> DownloadedMedia {
    throw .downloadFailed
  }
}

@MainActor
struct RemoteImageReuseTests {
  private let cache = DecodedImageCache(notifications: NotificationCenter())
  private let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 100, height: 100))

  private func until(_ condition: () -> Bool) async {
    await waitUntil { condition() }
  }

  private func picture() -> Data {
    UIGraphicsImageRenderer(size: CGSize(width: 100, height: 100))
      .jpegData(withCompressionQuality: 1) { context in
        UIColor.red.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
      }
  }

  private func view(_ source: String, side: CGFloat, media: NamedMedia) -> RemoteImage {
    RemoteImage(
      media: MediaReference(source: source), size: CGSize(width: side, height: side),
      repository: media, images: cache)
  }

  private var showsRed: Bool {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.preferredRange = .standard
    let shot = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 100), format: format)
      .image { context in window.layer.render(in: context.cgContext) }
    var pixel = [UInt8](repeating: 0, count: 4)
    guard let image = shot.cgImage?.cropping(to: CGRect(x: 15, y: 15, width: 1, height: 1)),
      let context = CGContext(
        data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return false }
    context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return pixel[0] > 200 && pixel[1] < 60 && pixel[2] < 60
  }

  @Test func onlyAPictureThatLoadedIsNoted() async {
    let media = NamedMedia(picture: picture())
    var noted: [String] = []
    func noting(_ source: String) -> RemoteImage {
      var shown = view(source, side: 100, media: media)
      shown.onLoaded = { noted.append(source) }
      return shown
    }
    let host = UIHostingController(rootView: noting("missing"))
    window.rootViewController = host
    window.makeKeyAndVisible()
    defer { window.isHidden = true }
    await until { media.requests.contains("missing") }

    host.rootView = noting("red")
    await until { noted.contains("red") }

    #expect(!noted.contains("missing"))
  }

  @Test func aViewReusedForAnotherPictureDoesNotKeepTheOldOne() async {
    let media = NamedMedia(picture: picture())
    let host = UIHostingController(rootView: view("red", side: 100, media: media))
    host.safeAreaRegions = []
    window.rootViewController = host
    window.makeKeyAndVisible()
    defer { window.isHidden = true }
    await until { showsRed }

    host.rootView = view("missing", side: 100, media: media)
    await until { media.requests.contains("missing") && !showsRed }
  }

  @Test func aNewSizeOfTheSamePictureKeepsShowingIt() async {
    let media = NamedMedia(picture: picture())
    let host = UIHostingController(rootView: view("red", side: 100, media: media))
    host.safeAreaRegions = []
    window.rootViewController = host
    window.makeKeyAndVisible()
    defer { window.isHidden = true }
    await until { showsRed }
    cache.close()

    host.rootView = view("red", side: 90, media: media)
    host.view.layoutIfNeeded()
    #expect(showsRed)
    await until { media.requests.count == 2 }
    #expect(showsRed)
  }
}

@MainActor
struct ForgottenStickerTests {
  private let bytes = EncodedImageCache()

  @Test func theEndOfASessionEmptiesTheStickerBytes() {
    let texts = MessageTextCache(encoded: bytes)
    bytes.store(Data([1]), for: "a", loadedIn: bytes.generation)
    texts.removeAll()
    #expect(bytes.data(for: "a") == nil)
    bytes.store(Data([1]), for: "a", loadedIn: bytes.generation)
    #expect(bytes.data(for: "a") != nil)
    texts.close()
    #expect(bytes.data(for: "a") == nil)
    bytes.store(Data([1]), for: "a", loadedIn: bytes.generation)
    #expect(bytes.data(for: "a") == nil)
    texts.open()
    bytes.store(Data([1]), for: "a", loadedIn: bytes.generation)
    #expect(bytes.data(for: "a") != nil)
  }

  @Test func aStickerStillLoadingDoesNotRefillAnEmptiedCache() async {
    let texts = MessageTextCache(encoded: bytes)
    let media = NamedMedia { await MainActor.run { texts.removeAll() } }
    let loaded = await StickerMedia.bytes(
      MediaReference(source: "sticker"), repository: media, cache: bytes)
    #expect(loaded != nil)
    #expect(bytes.data(for: "sticker") == nil)
  }
}
