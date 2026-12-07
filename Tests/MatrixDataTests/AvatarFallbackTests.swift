import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import MatrixData

struct AvatarFallbackTests {
  @Test func aFallbackAboveTheCapIsRefused() {
    let over = Data(count: MediaProxy.avatarFallbackMaxBytes + 1)
    #expect(MediaProxy.avatarFallback(over, width: 96, height: 96) == nil)
    #expect(MediaProxy.avatarFallback(over, width: 192, height: 192) == nil)
    let timeline = MediaProxy.avatarFallback(over, width: 800, height: 600)
    #expect(timeline?.count == over.count)
  }

  @Test func aFallbackUnderTheCapIsDownsampledBeforeCaching() throws {
    let data = try picture(width: 400, height: 200)
    let stored = try #require(MediaProxy.avatarFallback(data, width: 96, height: 96))
    let source = try #require(CGImageSourceCreateWithData(stored as CFData, nil))
    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    let width = try #require(properties?[kCGImagePropertyPixelWidth] as? Int)
    let height = try #require(properties?[kCGImagePropertyPixelHeight] as? Int)
    #expect(width <= 96)
    #expect(height <= 96)
    #expect(max(width, height) >= 1)
  }

  private func picture(width: Int, height: Int) throws -> Data {
    let context = try #require(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: 0, green: 0.4, blue: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = try #require(context.makeImage())
    let out = NSMutableData()
    let destination = try #require(
      CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    try #require(CGImageDestinationFinalize(destination))
    return out as Data
  }
}
