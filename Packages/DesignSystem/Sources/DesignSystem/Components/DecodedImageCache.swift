import SwiftUI

@MainActor
public final class DecodedImageCache {
  public static let shared = DecodedImageCache()
  public static let memoryWarning = Notification.Name(
    "UIApplicationDidReceiveMemoryWarningNotification")

  @MainActor private final class Load {
    var task: Task<UIImage?, Never>?
    var waiters = 0
    var isStale = false
  }

  private struct Key: Hashable {
    let source: String
    let pixels: Int

    var name: NSString { "\(pixels)|\(source)" as NSString }
  }

  private let storage = NSCache<NSString, UIImage>()
  private var sizes: [String: Set<Int>] = [:]
  private var loads: [Key: Load] = [:]
  private var isClosed = false
  private let notifications: NotificationCenter
  private var memoryObserver: (any NSObjectProtocol)?

  public init(
    totalCostLimit: Int = 64 * 1024 * 1024, notifications: NotificationCenter = .default
  ) {
    self.notifications = notifications
    storage.totalCostLimit = totalCostLimit
    memoryObserver = notifications.addObserver(
      forName: Self.memoryWarning, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.clear() }
    }
  }

  isolated deinit {
    if let memoryObserver { notifications.removeObserver(memoryObserver) }
  }

  public var totalCostLimit: Int { storage.totalCostLimit }

  public func image(source: String, pixels: Int) -> UIImage? {
    storage.object(forKey: Key(source: source, pixels: pixels).name)
  }

  public func store(_ image: UIImage, source: String, pixels: Int) {
    guard !isClosed else { return }
    sizes[source, default: []].insert(pixels)
    storage.setObject(
      image, forKey: Key(source: source, pixels: pixels).name, cost: Self.cost(of: image))
  }

  public func load(
    source: String, pixels: Int, produce: @escaping @Sendable () async -> UIImage?
  ) async -> UIImage? {
    if let cached = image(source: source, pixels: pixels) { return cached }
    guard !Task.isCancelled else { return nil }
    let key = Key(source: source, pixels: pixels)
    let load = loads[key] ?? start(key, produce: produce)
    load.waiters += 1
    let image = await withTaskCancellationHandler {
      await load.task?.value
    } onCancel: {
      Task { @MainActor in self.abandon(load, of: key) }
    }
    return Task.isCancelled ? nil : image
  }

  public func remove(source: String) {
    for pixels in sizes.removeValue(forKey: source) ?? [] {
      storage.removeObject(forKey: Key(source: source, pixels: pixels).name)
    }
    for (key, load) in loads where key.source == source {
      load.isStale = true
      loads[key] = nil
    }
  }

  public func removeAll() {
    for load in loads.values { load.isStale = true }
    loads.removeAll()
    clear()
  }

  public func close() {
    isClosed = true
    removeAll()
  }

  public func open() {
    isClosed = false
  }

  public static func cost(of image: UIImage) -> Int {
    if let decoded = image.cgImage { return decoded.bytesPerRow * decoded.height }
    let width = image.size.width * image.scale
    let height = image.size.height * image.scale
    return max(1, Int(width * height) * 4)
  }

  func waiters(source: String, pixels: Int) -> Int {
    loads[Key(source: source, pixels: pixels)]?.waiters ?? 0
  }

  private func clear() {
    sizes.removeAll()
    storage.removeAllObjects()
  }

  private func start(
    _ key: Key, produce: @escaping @Sendable () async -> UIImage?
  ) -> Load {
    let load = Load()
    load.task = Task(priority: .userInitiated) {
      let image = await produce()
      if !load.isStale {
        if let image { store(image, source: key.source, pixels: key.pixels) }
        loads[key] = nil
      }
      return image
    }
    loads[key] = load
    return load
  }

  private func abandon(_ load: Load, of key: Key) {
    load.waiters -= 1
    guard load.waiters == 0 else { return }
    load.task?.cancel()
    if loads[key] === load {
      load.isStale = true
      loads[key] = nil
    }
  }
}
