import ImageIO
import Testing
import UIKit
import UniformTypeIdentifiers

@testable import Room

struct AnimatedImageTests {
  @Test func downsampledFrameFitsTheTile() throws {
    let data = try GIFFixture.make(width: 480, height: 270, frames: 2)
    let frame = try #require(
      AnimatedImageDecoder.frame(from: data, maxPixelSize: 160, index: 0))
    #expect(frame.width <= 160)
    #expect(frame.height <= 160)
    #expect(max(frame.width, frame.height) == 160)
    #expect(frame.height == 90)
  }

  @Test @MainActor func reduceMotionShowsOneFrameAndDoesNotAnimate() throws {
    let data = try GIFFixture.make(width: 480, height: 270, frames: 2)
    let player = AnimatedImagePlayer(frame: CGRect(x: 0, y: 0, width: 160, height: 90))
    player.reduceMotion = { true }
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
    window.addSubview(player)
    player.display(data)
    #expect(player.shownFrames == 1)
    #expect(player.scheduledAnimation == false)
  }
}

private enum GIFFixture {
  static func make(width: Int, height: Int, frames: Int) throws -> Data {
    let data = NSMutableData()
    let destination = try #require(
      CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, frames, nil))
    for _ in 0..<frames {
      let image = try #require(solid(width: width, height: height))
      let frame = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.05]]
      CGImageDestinationAddImage(destination, image, frame as CFDictionary)
    }
    try #require(CGImageDestinationFinalize(destination))
    return data as Data
  }

  private static func solid(width: Int, height: Int) -> CGImage? {
    let space = CGColorSpaceCreateDeviceRGB()
    guard
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      )
    else { return nil }
    context.setFillColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()
  }
}
