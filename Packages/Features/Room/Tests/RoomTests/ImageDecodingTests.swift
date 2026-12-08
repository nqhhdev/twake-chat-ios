import CoreGraphics
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import Room

struct ImageDecodingTests {
  @Test func aCellOfThreeHundredPointsAtThreeScaleStaysWithinNineHundredPixels() throws {
    #expect(ImageDecoding.maxPixelSize(fitting: CGSize(width: 300, height: 300), scale: 3) == 900)
    let fixture = try #require(jpeg(width: 4000, height: 3000))
    #expect(ImageDecoding.longestSide(of: fixture) == 4000)
    let image = try #require(
      ImageDecoding.thumbnail(data: fixture, maxPixelSize: 900))
    let pixels = try #require(image.cgImage)
    #expect(max(pixels.width, pixels.height) <= 900)
    #expect(pixels.width > 0)
    #expect(pixels.height > 0)
  }

  @Test func bytesThatAreNotAPictureDecodeToNothing() {
    #expect(ImageDecoding.thumbnail(data: Data("nope".utf8), maxPixelSize: 900) == nil)
  }

  private func jpeg(width: Int, height: Int) -> Data? {
    guard
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    guard let image = context.makeImage() else { return nil }
    let data = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        data, UTType.jpeg.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(
      destination, image, [kCGImageDestinationLossyCompressionQuality: 0.5] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return data as Data
  }
}
