import SwiftUI

extension EnvironmentValues {
  @Entry public var avatarAccount: String? = nil
}

struct AvatarPicture: Sendable {
  static let buckets = [96, 192, 320]

  let pixels: Int
  let load: @Sendable () async -> Data?
  var decode: @Sendable (Data, Int) -> UIImage? = { AvatarPicture.downsampled($0, pixels: $1) }

  static func pixels(points: CGFloat, scale: CGFloat) -> Int {
    let wanted = Int((points * max(scale, 1)).rounded(.up))
    return buckets.first { wanted <= $0 } ?? buckets[buckets.count - 1]
  }

  @concurrent func image() async -> UIImage? {
    guard let data = await load(), !Task.isCancelled else { return nil }
    return decode(data, pixels)
  }

  static func downsampled(_ data: Data, pixels: Int) -> UIImage? {
    guard let image = UIImage(data: data) else { return nil }
    let width = image.size.width * image.scale
    let height = image.size.height * image.scale
    guard width > 0, height > 0 else { return nil }
    let side = CGFloat(pixels)
    let ratio = min(1, side / min(width, height), side * 4 / max(width, height))
    return image.preparingThumbnail(
      of: CGSize(width: (width * ratio).rounded(), height: (height * ratio).rounded()))
  }
}
