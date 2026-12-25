import XCTest

@testable import Room

final class ImageDownsamplePerformanceTests: XCTestCase {
  func testDownsampleOfATwelveMegapixelPicture() throws {
    let data = try MediaFixtures.checkerboard(width: 4000, height: 3000)
    var longestSide = 0
    measure(metrics: [XCTClockMetric(), XCTMemoryMetric()]) {
      autoreleasepool {
        let image = ImageDecoding.thumbnail(data: data, maxPixelSize: 900)?.cgImage
        longestSide = image.map { max($0.width, $0.height) } ?? 0
      }
    }
    XCTAssertEqual(longestSide, 900)
  }
}
