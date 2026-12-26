import CoreGraphics
import Foundation
import ImageIO
import OSLog
import UIKit

@globalActor
actor ImageDecodeWork {
  static let shared = ImageDecodeWork()

  private let queue = DispatchSerialQueue(
    label: "app.twake.ios.chat.image-decode", qos: .userInitiated)

  nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
}

enum ImageDecoding: Sendable {
  static let viewerNeighborMaxPixelSize = 1200

  private static let signposter = OSSignposter(
    subsystem: "app.twake.ios.chat", category: "Performance")

  static func maxPixelSize(fitting points: CGSize, scale: CGFloat) -> Int {
    let side = max(points.width, points.height) * scale
    guard side.isFinite, side > 0 else { return 1 }
    return max(1, Int(side.rounded(.up)))
  }

  static func thumbnail(data: Data, maxPixelSize: Int) -> UIImage? {
    guard let image = cgThumbnail(data: data, maxPixelSize: maxPixelSize) else { return nil }
    return UIImage(cgImage: image)
  }

  static func thumbnail(contentsOf url: URL, maxPixelSize: Int) -> UIImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, uncached),
      let image = cgThumbnail(of: source, maxPixelSize: maxPixelSize)
    else { return nil }
    return UIImage(cgImage: image)
  }

  static func shownSize(of url: URL) -> (width: Int, height: Int)? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, uncached),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = int(properties[kCGImagePropertyPixelWidth]),
      let height = int(properties[kCGImagePropertyPixelHeight])
    else { return nil }
    let isTurned = (int(properties[kCGImagePropertyOrientation]) ?? 1) >= 5
    return isTurned ? (height, width) : (width, height)
  }

  private static var uncached: CFDictionary {
    [kCGImageSourceShouldCache: false] as CFDictionary
  }

  static func longestSide(of data: Data) -> Int? {
    guard
      let source = CGImageSourceCreateWithData(
        data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = int(properties[kCGImagePropertyPixelWidth]),
      let height = int(properties[kCGImagePropertyPixelHeight])
    else { return nil }
    return max(width, height)
  }

  private static func cgThumbnail(data: Data, maxPixelSize: Int) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, uncached) else { return nil }
    return cgThumbnail(of: source, maxPixelSize: maxPixelSize)
  }

  private static func cgThumbnail(of source: CGImageSource, maxPixelSize: Int) -> CGImage? {
    let interval = signposter.beginInterval("ImageDecode")
    defer { signposter.endInterval("ImageDecode", interval) }
    let options =
      [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize),
        kCGImageSourceShouldCacheImmediately: true,
      ] as CFDictionary
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
  }

  private static func int(_ value: Any?) -> Int? {
    switch value {
    case let number as Int: number
    case let number as NSNumber: number.intValue
    default: nil
    }
  }
}
