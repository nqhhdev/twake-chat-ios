import Domain
import UIKit

@MainActor
public final class MessageTextCache {
  public static let shared = MessageTextCache()
  static let countLimit = 600
  static let costLimit = 1_000_000
  static let backgroundThreshold = 8_000

  private final class Entry<Value> {
    let value: Value
    init(_ value: Value) { self.value = value }
  }

  private let parse: @Sendable (String) -> AttributedString
  private let detect: (String) -> URL?
  private let texts = NSCache<NSString, Entry<AttributedString>>()
  private let links = NSCache<NSString, Entry<URL?>>()
  private var generation = 0
  private var memoryWarning: (any NSObjectProtocol)?

  init(
    parse: @escaping @Sendable (String) -> AttributedString = { MessageTextCache.parsed($0) },
    detect: @escaping (String) -> URL? = { MessageTextCache.detectedLink(in: $0) },
    notifications: NotificationCenter = .default
  ) {
    self.parse = parse
    self.detect = detect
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

  func loadText(for source: String) async -> AttributedString {
    if let cached = cachedText(for: source) { return cached }
    let started = generation
    let parse = parse
    let text = await Task.detached(priority: .userInitiated) { parse(source) }.value
    if started == generation { store(text, for: source) }
    return text
  }

  func link(in source: String) -> URL? {
    if let cached = links.object(forKey: source as NSString) { return cached.value }
    let link = detect(source)
    links.setObject(Entry(link), forKey: source as NSString, cost: source.utf16.count)
    return link
  }

  public func removeAll() {
    generation += 1
    texts.removeAllObjects()
    links.removeAllObjects()
  }

  private func store(_ text: AttributedString, for source: String) {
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

  nonisolated static func detectedLink(in text: String) -> URL? {
    guard let detector = MatrixHTML.linkDetector else { return nil }
    return detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
      .lazy.compactMap(\.url)
      .first { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
  }
}
