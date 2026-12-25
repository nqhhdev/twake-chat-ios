import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import Room

final class ImageDownsamplePerformanceTests: XCTestCase {
  func testDownsampleOfATwelveMegapixelPicture() throws {
    let data = try Self.photo(width: 4000, height: 3000)
    var longestSide = 0
    measure(metrics: [XCTClockMetric(), XCTMemoryMetric()]) {
      autoreleasepool {
        let image = ImageDecoding.thumbnail(data: data, maxPixelSize: 900)?.cgImage
        longestSide = image.map { max($0.width, $0.height) } ?? 0
      }
    }
    XCTAssertEqual(longestSide, 900)
  }

  private static func photo(width: Int, height: Int) throws -> Data {
    var pixels = [UInt32](repeating: 0, count: width * height)
    pixels.withUnsafeMutableBufferPointer { buffer in
      var seed: UInt32 = 1
      for y in 0..<height {
        for x in 0..<width {
          seed = seed &* 1_664_525 &+ 1_013_904_223
          let noise = seed >> 27
          let red = UInt32(x * 224 / width) + noise
          let green = UInt32(y * 224 / height) + noise
          let blue = UInt32((x + y) * 224 / (width + height)) + noise
          buffer[y * width + x] = red | green << 8 | blue << 16
        }
      }
    }
    let output = NSMutableData()
    let bytes = pixels.withUnsafeBytes { Data($0) }
    let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
    let image = try XCTUnwrap(
      CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    let destination = try XCTUnwrap(
      CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    return output as Data
  }
}
