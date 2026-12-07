import Testing

@testable import Domain

struct AvatarPixelsTests {
  @Test func screensPickTheNearestBucket() {
    #expect(AvatarPixels.nearest(points: 32, scale: 3) == 96)
    #expect(AvatarPixels.nearest(points: 32, scale: 2) == 96)
    #expect(AvatarPixels.nearest(points: 52, scale: 2) == 96)
    #expect(AvatarPixels.nearest(points: 52, scale: 3) == 192)
    #expect(AvatarPixels.nearest(points: 96, scale: 3) == 192)
    #expect(AvatarPixels.nearest(pixels: 112) == 96)
    #expect(AvatarPixels.nearest(pixels: 96) == 96)
    #expect(AvatarPixels.nearest(pixels: 192) == 192)
  }
}
