import DesignSystem
import Domain
import ImageIO
import SwiftUI
import UIKit

enum AnimatedImageDecoder {
  static func frameCount(of data: Data) -> Int {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return 0 }
    return CGImageSourceGetCount(source)
  }

  static func frame(from data: Data, maxPixelSize: Int, index: Int) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let options =
      [
        kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize),
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
      ] as CFDictionary
    return CGImageSourceCreateThumbnailAtIndex(source, index, options)
  }

  static func scaled(_ image: CGImage, maxPixelSize: Int) -> CGImage {
    let longest = max(image.width, image.height)
    guard longest > maxPixelSize, maxPixelSize > 0 else { return image }
    let scale = CGFloat(maxPixelSize) / CGFloat(longest)
    let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
    let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
    guard
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      )
    else { return image }
    context.interpolationQuality = .medium
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage() ?? image
  }
}

final class EncodedImageCache: @unchecked Sendable {
  static let shared = EncodedImageCache()
  private let store = NSCache<NSString, NSData>()
  private let lock = NSLock()
  private var session = 0
  private var isClosed = false

  init() {
    store.totalCostLimit = 8 * 1024 * 1024
    NotificationCenter.default.addObserver(
      forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
    ) { [weak self] _ in
      self?.store.removeAllObjects()
    }
  }

  var generation: Int { lock.withLock { session } }

  func data(for key: String) -> Data? {
    store.object(forKey: key as NSString).map { Data(referencing: $0) }
  }

  func store(_ data: Data, for key: String, loadedIn generation: Int) {
    lock.withLock {
      guard !isClosed, generation == session else { return }
      store.setObject(data as NSData, forKey: key as NSString, cost: data.count)
    }
  }

  func removeAll() {
    lock.withLock {
      session += 1
      store.removeAllObjects()
    }
  }

  func close() {
    lock.withLock { isClosed = true }
    removeAll()
  }

  func open() {
    lock.withLock { isClosed = false }
  }

  func load(_ url: URL) async -> Data? {
    let key = url.absoluteString
    if let cached = data(for: key) { return cached }
    let started = generation
    guard let (bytes, response) = try? await URLSession.shared.data(from: url),
      (response as? HTTPURLResponse)?.statusCode == 200
    else { return nil }
    store(bytes, for: key, loadedIn: started)
    return bytes
  }
}

enum StickerMedia {
  static let thumbnailSide = 160

  static func bytes(
    _ media: MediaReference, repository: any MediaRepository, cache: EncodedImageCache = .shared
  ) async -> Data? {
    let key = media.thumbnailSource ?? media.source
    if let cached = cache.data(for: key) { return cached }
    let started = cache.generation
    var loaded: Data?
    if media.thumbnailSource != nil {
      loaded = try? await repository.thumbnail(
        media, width: thumbnailSide, height: thumbnailSide)
    }
    if loaded == nil { loaded = try? await repository.content(media) }
    if let loaded { cache.store(loaded, for: key, loadedIn: started) }
    return loaded
  }
}

final class AnimatedImagePlayer: UIView {
  var reduceMotion: () -> Bool = { UIAccessibility.isReduceMotionEnabled }
  override var contentMode: UIView.ContentMode {
    get { imageView.contentMode }
    set { imageView.contentMode = newValue }
  }
  private let imageView = UIImageView()
  private var imageData: Data?
  private var playback: Task<Void, Never>?
  private var gate: PlaybackGate?
  private var appliedPixels = 0
  private(set) var scheduledAnimation = false
  private(set) var shownFrames = 0

  override init(frame: CGRect) {
    super.init(frame: frame)
    imageView.clipsToBounds = true
    imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    imageView.frame = bounds
    addSubview(imageView)
    setContentHuggingPriority(.defaultLow, for: .horizontal)
    setContentHuggingPriority(.defaultLow, for: .vertical)
    setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    setContentCompressionResistancePriority(.defaultLow, for: .vertical)
  }

  required init?(coder: NSCoder) { nil }

  deinit { gate?.cancel() }

  func display(_ data: Data) {
    guard data != imageData else { return }
    imageData = data
    appliedPixels = 0
    start()
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    appliedPixels = 0
    start()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    imageView.frame = bounds
    guard imageData != nil, maxPixelSize() != appliedPixels else { return }
    start()
  }

  func replaceFrame(_ image: CGImage) {
    imageView.image = UIImage(cgImage: image)
  }

  private func maxPixelSize() -> Int {
    let scale = window?.screen.scale ?? traitCollection.displayScale
    let points = max(bounds.width, bounds.height)
    guard points > 0 else { return 1 }
    return max(1, Int((points * scale).rounded()))
  }

  private func start() {
    playback?.cancel()
    playback = nil
    gate?.cancel()
    gate = nil
    scheduledAnimation = false
    guard let imageData else { return }
    let pixels = maxPixelSize()
    appliedPixels = pixels
    if let frame = AnimatedImageDecoder.frame(from: imageData, maxPixelSize: pixels, index: 0) {
      imageView.image = UIImage(cgImage: frame)
      shownFrames = 1
    }
    guard AnimatedImageDecoder.frameCount(of: imageData) > 1, !reduceMotion(), window != nil else {
      return
    }
    let gate = PlaybackGate()
    self.gate = gate
    scheduledAnimation = true
    let data = imageData
    let sink = FrameSink(player: self, gate: gate)
    playback = Task.detached {
      CGAnimateImageDataWithBlock(data as CFData, nil) { _, image, stop in
        if gate.stopped {
          stop.pointee = true
          return
        }
        sink.show(AnimatedImageDecoder.scaled(image, maxPixelSize: pixels))
      }
    }
  }
}

private final class PlaybackGate: @unchecked Sendable {
  private let lock = NSLock()
  private var stop = false

  var stopped: Bool {
    lock.lock()
    defer { lock.unlock() }
    return stop
  }

  func cancel() {
    lock.lock()
    stop = true
    lock.unlock()
  }
}

private final class FrameSink: @unchecked Sendable {
  weak var player: AnimatedImagePlayer?
  let gate: PlaybackGate

  init(player: AnimatedImagePlayer, gate: PlaybackGate) {
    self.player = player
    self.gate = gate
  }

  func show(_ image: CGImage) {
    DispatchQueue.main.async { [weak self] in
      guard let self, !self.gate.stopped else { return }
      self.player?.replaceFrame(image)
    }
  }
}

struct AnimatedImage: View {
  let url: URL
  @State private var data: Data?

  var body: some View {
    ZStack {
      Rectangle().fill(SysColors.surface)
      AnimatedImagePlayerRepresentable(data: data, contentMode: .scaleAspectFill)
    }
    .task(id: url) { data = await EncodedImageCache.shared.load(url) }
  }
}

struct AnimatedImagePlayerRepresentable: UIViewRepresentable {
  let data: Data?
  var contentMode: UIView.ContentMode = .scaleAspectFit

  func makeUIView(context: Context) -> AnimatedImagePlayer {
    let view = AnimatedImagePlayer()
    view.contentMode = contentMode
    if let data { view.display(data) }
    return view
  }

  func updateUIView(_ view: AnimatedImagePlayer, context: Context) {
    view.contentMode = contentMode
    if let data { view.display(data) }
  }
}
