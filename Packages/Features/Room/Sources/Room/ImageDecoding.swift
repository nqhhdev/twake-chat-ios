import CoreGraphics
import Foundation
import ImageIO
import UIKit

enum ImageDecoding: Sendable {
  static let viewerNeighborMaxPixelSize = 1200

  static func maxPixelSize(fitting points: CGSize, scale: CGFloat) -> Int {
    let side = max(points.width, points.height) * scale
    guard side.isFinite, side > 0 else { return 1 }
    return max(1, Int(side.rounded(.up)))
  }

  static func thumbnail(data: Data, maxPixelSize: Int) -> UIImage? {
    guard let image = cgThumbnail(data: data, maxPixelSize: maxPixelSize) else { return nil }
    return UIImage(cgImage: image)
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
    guard
      let source = CGImageSourceCreateWithData(
        data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
    else { return nil }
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
