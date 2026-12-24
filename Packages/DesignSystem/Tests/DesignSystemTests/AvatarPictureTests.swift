import SwiftUI
import Testing

@testable import DesignSystem

@MainActor
struct AvatarPictureTests {
  private let cache = DecodedImageCache(notifications: NotificationCenter())
  private let image = UIImage(systemName: "circle")!

  @Test func aHitGivesTheSameInstance() async {
    cache.store(image, source: "a", pixels: 96, account: "@alice:example.org")
    let hit = await cache.load(source: "a", pixels: 96, account: "@alice:example.org") { nil }
    #expect(hit === image)
  }

  @Test func theKeyHoldsAccountSourceAndSize() {
    cache.store(image, source: "a", pixels: 96, account: "@alice:example.org")
    #expect(cache.image(source: "a", pixels: 96, account: "@bob:example.org") == nil)
    #expect(cache.image(source: "b", pixels: 96, account: "@alice:example.org") == nil)
    #expect(cache.image(source: "a", pixels: 192, account: "@alice:example.org") == nil)
    #expect(cache.image(source: "a", pixels: 96) == nil)
  }

  @Test func avatarsAndPicturesHaveTheirOwnLimit() {
    let limited = DecodedImageCache(
      totalCostLimit: 1_000, avatarCostLimit: 500, notifications: NotificationCenter())
    #expect(limited.totalCostLimit == 1_000)
    #expect(limited.avatarCostLimit == 500)
  }

  @Test func clearingAndSigningOutEmptyAvatars() {
    cache.store(image, source: "a", pixels: 96, account: "@alice:example.org")
    cache.close()
    #expect(cache.image(source: "a", pixels: 96, account: "@alice:example.org") == nil)
    cache.store(image, source: "a", pixels: 96, account: "@alice:example.org")
    #expect(cache.image(source: "a", pixels: 96, account: "@alice:example.org") == nil)
  }

  @Test func aMemoryWarningEmptiesAvatars() {
    let notifications = NotificationCenter()
    let watched = DecodedImageCache(notifications: notifications)
    watched.store(image, source: "a", pixels: 96, account: "@alice:example.org")
    notifications.post(name: DecodedImageCache.memoryWarning, object: nil)
    #expect(watched.image(source: "a", pixels: 96, account: "@alice:example.org") == nil)
  }

  @Test func sizesAreBucketed() {
    #expect(AvatarPicture.pixels(points: 28, scale: 3) == 96)
    #expect(AvatarPicture.pixels(points: 32, scale: 3) == 96)
    #expect(AvatarPicture.pixels(points: 52, scale: 3) == 192)
    #expect(AvatarPicture.pixels(points: 104, scale: 3) == 320)
    #expect(AvatarPicture.pixels(points: 200, scale: 3) == 320)
  }

  @Test func theOriginalIsDownsampledToTheShortSide() throws {
    let data = picture(width: 800, height: 400)
    let small = try #require(AvatarPicture.downsampled(data, pixels: 96)?.cgImage)
    #expect(small.width == 192)
    #expect(small.height == 96)
    #expect(AvatarPicture.downsampled(Data("nope".utf8), pixels: 96) == nil)
  }

  @Test func decodingRunsOffTheMainActor() async {
    var avatar = AvatarPicture(pixels: 96) { Data() }
    avatar.decode = { _, _ in
      Thread.isMainThread ? nil : UIImage(systemName: "circle")
    }
    #expect(await avatar.image() != nil)
  }

  @Test func aReusedAvatarDoesNotKeepTheOldPicture() {
    let alice = TwakeAvatar.Request(account: "@me:example.org", source: "a", pixels: 96)
    let loaded = TwakeAvatar.Loaded(request: alice, image: image)
    let person = TwakeAvatar.Request(account: "@me:example.org", source: "b", pixels: 96)
    let account = TwakeAvatar.Request(account: "@other:example.org", source: "a", pixels: 96)
    #expect(TwakeAvatar.kept(loaded, for: alice) === image)
    #expect(TwakeAvatar.kept(loaded, for: person) == nil)
    #expect(TwakeAvatar.kept(loaded, for: account) == nil)
  }

  private func picture(width: Int, height: Int) -> Data {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(
      size: CGSize(width: width, height: height), format: format
    ).pngData { context in
      context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }
  }
}
