import Domain
import UIKit

@MainActor
public final class MessageTextCache {
  public static let shared = MessageTextCache(encoded: .shared)
  static let countLimit = 600
  static let costLimit = 1_000_000
  static let backgroundThreshold = 8_000

  @MainActor private final class Load {
    let task: Task<AttributedString?, Never>
    var waiters = 0
    init(_ task: Task<AttributedString?, Never>) { self.task = task }
  }

  private actor Parser {
    func parsed(
      _ source: String, with parse: @Sendable (String) -> AttributedString
    ) -> AttributedString? {
      Task.isCancelled ? nil : parse(source)
    }
  }

  private final class Entry<Value> {
    let value: Value
    init(_ value: Value) { self.value = value }
  }

  let emotes = EmoteResizeCache()
  private let encoded: EncodedImageCache
  private let parse: @Sendable (String) -> AttributedString
  let detector: NSDataDetector?
  private let parser = Parser()
  private let parsingExecutor: (any TaskExecutor)?
  private var loads: [NSString: Load] = [:]
  private var isClosed = false
  private let texts = NSCache<NSString, Entry<AttributedString>>()
  private let links = NSCache<NSString, Entry<URL?>>()
  private var generation = 0
  private var memoryWarning: (any NSObjectProtocol)?

  init(
    parse: @escaping @Sendable (String) -> AttributedString = { MessageTextCache.parsed($0) },
    detector: NSDataDetector? = MatrixHTML.linkDetector,
    notifications: NotificationCenter = .default,
    encoded: EncodedImageCache = EncodedImageCache(),
    parsingExecutor: (any TaskExecutor)? = nil
  ) {
    self.parsingExecutor = parsingExecutor
    self.encoded = encoded
    self.parse = parse
    self.detector = detector
    texts.countLimit = Self.countLimit
    texts.totalCostLimit = Self.costLimit
    links.countLimit = Self.countLimit
    links.totalCostLimit = Self.costLimit
    memoryWarning = notifications.addObserver(
      forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.removeAll() }
    }
  }

  func text(for source: String) -> AttributedString {
    if let cached = cachedText(for: source) { return cached }
    let text = parse(source)
    store(text, for: source)
    return text
  }

  func cachedText(for source: String) -> AttributedString? {
    texts.object(forKey: source as NSString)?.value
  }

  func waiters(for source: String) -> Int {
    loads[source as NSString]?.waiters ?? 0
  }

  func loadText(for source: String) async -> AttributedString? {
    if let cached = cachedText(for: source) { return cached }
    let key = source as NSString
    let load = loads[key] ?? startLoad(of: source)
    load.waiters += 1
    let text = await withTaskCancellationHandler {
      await load.task.value
    } onCancel: {
      Task { @MainActor in self.abandon(load, of: source) }
    }
    return Task.isCancelled ? nil : text
  }

  private func startLoad(of source: String) -> Load {
    let key = source as NSString
    let started = generation
    let parse = parse
    let parser = parser
    let executor = parsingExecutor
    let load = Load(
      Task(priority: .userInitiated) {
        let text = await withTaskExecutorPreference(executor) {
          await parser.parsed(source, with: parse)
        }
        if let text, started == generation {
          store(text, for: source)
          loads[key] = nil
        }
        return text
      })
    loads[key] = load
    return load
  }

  private func abandon(_ load: Load, of source: String) {
    let key = source as NSString
    load.waiters -= 1
    guard load.waiters == 0, loads[key] === load else { return }
    load.task.cancel()
    loads[key] = nil
  }

  func link(in source: String) -> URL? {
    if let cached = links.object(forKey: source as NSString) { return cached.value }
    let link = detectedLink(in: source)
    if !isClosed {
      links.setObject(Entry(link), forKey: source as NSString, cost: source.utf16.count)
    }
    return link
  }

  public func removeAll() {
    generation += 1
    loads.removeAll()
    texts.removeAllObjects()
    links.removeAllObjects()
    emotes.removeAll()
    encoded.removeAll()
  }

  public func close() {
    isClosed = true
    encoded.close()
    removeAll()
  }

  public func open() {
    isClosed = false
    encoded.open()
  }

  private func store(_ text: AttributedString, for source: String) {
    guard !isClosed else { return }
    texts.setObject(Entry(text), forKey: source as NSString, cost: source.utf16.count)
  }

  nonisolated static func parsed(_ source: String) -> AttributedString {
    let parsed =
      (try? AttributedString(
        markdown: source,
        options: .init(
          allowsExtendedAttributes: false, interpretedSyntax: .inlineOnlyPreservingWhitespace,
          failurePolicy: .returnPartiallyParsedIfPossible)))
      ?? AttributedString(source)
    return MatrixHTML.linkingBareAddresses(parsed)
  }

  private func detectedLink(in text: String) -> URL? {
    guard let detector else { return nil }
    return detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
      .lazy.compactMap(\.url)
      .first { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
  }
}
