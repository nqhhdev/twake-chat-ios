import Testing
import UIKit

@testable import DesignSystem

struct AvatarImageCacheTests {
  @Test func aHitReturnsTheSameInstanceAndTheKeyIncludesTheSize() {
    let cache = AvatarImageCache()
    let image = UIImage(systemName: "circle")!
    cache.store(image, source: "mxc://example.org/a", pixels: 96)
    #expect(cache.image(source: "mxc://example.org/a", pixels: 96) === image)
    #expect(cache.image(source: "mxc://example.org/a", pixels: 192) == nil)
    #expect(cache.image(source: "mxc://example.org/b", pixels: 96) == nil)
  }

  @Test func theCacheHonoursItsCostLimitAndClearsOnAMemoryWarning() {
    let cost = 96 * 96 * 4
    let cache = AvatarImageCache(totalCostLimit: cost)
    #expect(cache.totalCostLimit == cost)
    let first = UIImage(systemName: "circle")!
    let second = UIImage(systemName: "square")!
    cache.store(first, source: "a", pixels: 96)
    cache.store(second, source: "b", pixels: 96)
    #expect(cache.image(source: "a", pixels: 96) == nil)
    #expect(cache.image(source: "b", pixels: 96) === second)
    NotificationCenter.default.post(name: AvatarImageCache.memoryWarning, object: nil)
    #expect(cache.image(source: "b", pixels: 96) == nil)
  }

  @Test func displaySizePicksTheSameBucketsAsTheRequest() {
    #expect(AvatarImageCache.pixels(points: 32, scale: 3) == 96)
    #expect(AvatarImageCache.pixels(points: 52, scale: 3) == 192)
    #expect(AvatarImageCache.pixels(points: 52, scale: 2) == 96)
  }
}
