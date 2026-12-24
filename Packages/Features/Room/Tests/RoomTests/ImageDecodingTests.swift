import CoreGraphics
import Foundation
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

struct ShownSizeTests {
  @Test(arguments: [(1, 40, 20), (3, 40, 20), (6, 20, 40), (8, 20, 40)])
  func theSizeIsReadWithItsOrientation(orientation: Int, width: Int, height: Int) throws {
    let url = try picture(orientation: orientation)
    defer { try? FileManager.default.removeItem(at: url) }
    let size = try #require(ImageDecoding.shownSize(of: url))
    #expect(size.width == width)
    #expect(size.height == height)
  }

  @Test func theSizeNeedsOnlyTheHeaderNotThePixels() throws {
    let url = try picture(orientation: 1)
    defer { try? FileManager.default.removeItem(at: url) }
    let whole = try Data(contentsOf: url)
    let scan = try #require(whole.range(of: Data([0xFF, 0xDA])))
    try whole.prefix(scan.upperBound + 12).write(to: url)
    let size = try #require(ImageDecoding.shownSize(of: url))
    #expect(size.width == 40)
    #expect(size.height == 20)
  }

  @Test func aFileThatIsNoPictureHasNoSize() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data("plain".utf8).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    #expect(ImageDecoding.shownSize(of: url) == nil)
  }

  private func picture(orientation: Int) throws -> URL {
    let context = try #require(
      CGContext(
        data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let image = try #require(context.makeImage())
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).jpg")
    let destination = try #require(
      CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(
      destination, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
    return url
  }
}
