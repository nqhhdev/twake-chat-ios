import CoreGraphics
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import MatrixData

struct MediaThumbnailFallbackTests {
  @Test func aLargePictureFallsBackWithinTheAskedSide() throws {
    let fixture = try #require(jpeg(width: 4000, height: 3000))
    let thumb = try #require(MediaProxy.downsampledThumbnail(fixture, maxPixelSize: 900))
    let size = try #require(pixelSize(of: thumb))
    #expect(max(size.width, size.height) <= 900)
    #expect(size.width > 0)
    #expect(size.height > 0)
  }

  @Test func bytesThatAreNotAPictureAreNotAThumbnail() {
    #expect(MediaProxy.downsampledThumbnail(Data("nope".utf8), maxPixelSize: 900) == nil)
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

  private func pixelSize(of data: Data) -> (width: Int, height: Int)? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    else { return nil }
    let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue
    let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
    guard let width, let height else { return nil }
    return (width, height)
  }
}
