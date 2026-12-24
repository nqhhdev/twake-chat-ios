import SwiftUI
import Testing

@testable import DesignSystem

@MainActor
private final class Source {
  private(set) var decodes = 0
  private(set) var started = 0
  private var isOpen: Bool
  private var waiting: [CheckedContinuation<Void, Never>] = []
  let image = UIImage(systemName: "circle")!

  init(isOpen: Bool = true) { self.isOpen = isOpen }

  func produce() async -> UIImage? {
    started += 1
    if !isOpen { await withCheckedContinuation { waiting.append($0) } }
    guard !Task.isCancelled else { return nil }
    decodes += 1
    return image
  }

  func open() {
    isOpen = true
    for waiter in waiting { waiter.resume() }
    waiting = []
  }
}

@MainActor
struct DecodedImageCacheTests {
  private let cache = DecodedImageCache(notifications: NotificationCenter())

  private func load(
    _ source: Source, from cache: DecodedImageCache, key: String = "a", pixels: Int = 96
  ) -> Task<UIImage?, Never> {
    Task { await cache.load(source: key, pixels: pixels) { await source.produce() } }
  }

  private func until(_ condition: () -> Bool) async {
    for _ in 0..<5_000 {
      if condition() { return }
      try? await Task.sleep(for: .milliseconds(1))
    }
    Issue.record("the condition was never met")
  }

  @Test func aSecondRequestForTheSameSourceAndSizeDoesNotDecodeAgain() async {
    let source = Source()
    let first = await load(source, from: cache).value
    let second = await load(source, from: cache).value
    #expect(first === source.image)
    #expect(second === source.image)
    #expect(source.decodes == 1)
    #expect(cache.image(source: "a", pixels: 96) === source.image)
  }

  @Test func anotherSizeOrSourceDecodesItsOwnImage() async {
    let source = Source()
    _ = await load(source, from: cache).value
    _ = await load(source, from: cache, pixels: 192).value
    _ = await load(source, from: cache, key: "b").value
    #expect(source.decodes == 3)
  }

  @Test func aCancelledLoadDoesNotDecode() async {
    let source = Source(isOpen: false)
    let row = load(source, from: cache)
    await until { source.started == 1 }
    row.cancel()
    await until { cache.waiters(source: "a", pixels: 96) == 0 }
    source.open()
    #expect(await row.value == nil)
    #expect(source.decodes == 0)
    #expect(cache.image(source: "a", pixels: 96) == nil)
  }

  @Test func twoRowsShareOneDecodeAndOneLeavingKeepsTheOthersLoad() async {
    let source = Source(isOpen: false)
    let first = load(source, from: cache)
    let second = load(source, from: cache)
    await until { cache.waiters(source: "a", pixels: 96) == 2 }
    first.cancel()
    await until { cache.waiters(source: "a", pixels: 96) == 1 }
    source.open()
    #expect(await second.value === source.image)
    #expect(await first.value == nil)
    #expect(source.started == 1)
    #expect(source.decodes == 1)
  }

  @Test func aLoadStillRunningDoesNotRefillAnEmptiedCache() async {
    let source = Source(isOpen: false)
    let row = load(source, from: cache)
    await until { source.started == 1 }
    cache.removeAll()
    source.open()
    _ = await row.value
    #expect(cache.image(source: "a", pixels: 96) == nil)
  }

  @Test func removingASourceForgetsEverySizeAndItsRunningLoad() async {
    let source = Source()
    _ = await load(source, from: cache).value
    _ = await load(source, from: cache, pixels: 192).value
    _ = await load(source, from: cache, key: "b").value
    let slow = Source(isOpen: false)
    let row = load(slow, from: cache, pixels: 300)
    await until { slow.started == 1 }
    cache.remove(source: "a")
    slow.open()
    _ = await row.value
    #expect(cache.image(source: "a", pixels: 96) == nil)
    #expect(cache.image(source: "a", pixels: 192) == nil)
    #expect(cache.image(source: "a", pixels: 300) == nil)
    #expect(cache.image(source: "b", pixels: 96) != nil)
  }

  @Test func aClosedCacheKeepsNothingUntilItOpens() async {
    let source = Source()
    _ = await load(source, from: cache).value
    cache.close()
    #expect(cache.image(source: "a", pixels: 96) == nil)
    _ = await load(source, from: cache).value
    #expect(cache.image(source: "a", pixels: 96) == nil)
    cache.open()
    _ = await load(source, from: cache).value
    #expect(cache.image(source: "a", pixels: 96) != nil)
  }

  @Test func aMemoryWarningEmptiesTheCache() async {
    let notifications = NotificationCenter()
    let cache = DecodedImageCache(notifications: notifications)
    let source = Source()
    _ = await load(source, from: cache).value
    notifications.post(name: DecodedImageCache.memoryWarning, object: nil)
    await until { cache.image(source: "a", pixels: 96) == nil }
    #expect(DecodedImageCache.memoryWarning == UIApplication.didReceiveMemoryWarningNotification)
  }

  @Test func theCostIsTheDecodedBytesAndTheCacheIsBounded() {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let image = UIGraphicsImageRenderer(size: CGSize(width: 10, height: 20), format: format)
      .image { context in
        UIColor.red.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 10, height: 20))
      }
    #expect(DecodedImageCache.cost(of: image) >= 10 * 20 * 4)
    #expect(DecodedImageCache(totalCostLimit: 1_000).totalCostLimit == 1_000)
  }
}
