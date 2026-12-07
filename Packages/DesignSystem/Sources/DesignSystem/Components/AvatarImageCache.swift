import SwiftUI

public final class AvatarImageCache: @unchecked Sendable {
  public static let shared = AvatarImageCache()
  public static let memoryWarning = Notification.Name(
    "UIApplicationDidReceiveMemoryWarningNotification")

  private let storage = NSCache<NSString, UIImage>()
  private let limit: Int
  private let lock = NSLock()
  private var costs: [String: Int] = [:]
  private var memoryObserver: NSObjectProtocol?

  public init(
    totalCostLimit: Int = 32 * 1024 * 1024, memoryWarning: Notification.Name = memoryWarning
  ) {
    limit = totalCostLimit
    storage.totalCostLimit = totalCostLimit
    memoryObserver = NotificationCenter.default.addObserver(
      forName: memoryWarning, object: nil, queue: nil
    ) { [weak self] _ in
      self?.clear()
    }
  }

  deinit {
    if let memoryObserver { NotificationCenter.default.removeObserver(memoryObserver) }
  }

  public var totalCostLimit: Int { limit }

  public func image(source: String, pixels: Int) -> UIImage? {
    storage.object(forKey: Self.key(source, pixels))
  }

  public func store(_ image: UIImage, source: String, pixels: Int) {
    let key = "\(source)|\(pixels)"
    let cost = max(pixels * pixels * 4, 1)
    lock.lock()
    costs[key] = cost
    var total = costs.values.reduce(0, +)
    if total > limit {
      for old in costs.keys.filter({ $0 != key }) {
        guard total > limit, let oldCost = costs[old] else { continue }
        storage.removeObject(forKey: old as NSString)
        costs[old] = nil
        total -= oldCost
      }
    }
    lock.unlock()
    storage.setObject(image, forKey: key as NSString, cost: cost)
  }

  public func clear() {
    lock.lock()
    costs.removeAll()
    lock.unlock()
    storage.removeAllObjects()
  }

  public static func pixels(points: CGFloat, scale: CGFloat) -> Int {
    let wanted = Int((points * max(scale, 1)).rounded())
    if abs(wanted - 96) <= abs(wanted - 192) { return 96 }
    return 192
  }

  public static func decoded(_ data: Data, pixels: Int) -> UIImage? {
    guard let image = UIImage(data: data) else { return nil }
    let side = CGSize(width: pixels, height: pixels)
    return image.preparingThumbnail(of: side) ?? image
  }

  private static func key(_ source: String, _ pixels: Int) -> NSString {
    "\(source)|\(pixels)" as NSString
  }
}
