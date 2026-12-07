import Foundation

public enum AvatarPixels: Sendable {
  public static let small = 96
  public static let large = 192

  public static func nearest(points: Double, scale: Double) -> Int {
    nearest(pixels: Int((points * max(scale, 1)).rounded()))
  }

  public static func nearest(pixels: Int) -> Int {
    if abs(pixels - small) <= abs(pixels - large) { return small }
    return large
  }
}
