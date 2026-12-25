import AppShared
import Domain
import Foundation
import MatrixRustSDK
import os

public actor LinkPreviewProxy: LinkPreviewRepository {
  static let capacity = 200
  static let retryDelay = Duration.seconds(300)

  static var sessionConfiguration: URLSessionConfiguration {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil
    return configuration
  }

  struct Account: Sendable {
    let homeserver: URL
    let userId: String
    let accessToken: String

    var owner: String { "\(userId) \(homeserver.absoluteString)" }
  }

  enum RoomPrivacy: Sendable {
    case open
    case encrypted
    case unknown
  }

  private enum Entry {
    case answered(LinkPreview?)
    case failed(ContinuousClock.Instant)

    var preview: LinkPreview? {
      guard case .answered(let preview) = self else { return nil }
      return preview
    }
  }

  private struct CardKey: Hashable {
    let url: URL
    let roomId: String
    let width: Int
  }

  private struct CardHeights {
    var heights: [CardKey: Double] = [:]
    var order: [CardKey] = []
  }

  private struct Pending {
    let task: Task<LinkPreview?, Never>
    var waiters: Set<UUID>
  }

  private enum Answer {
    case answered(LinkPreview?)
    case unavailable
  }

  private let privacy: @Sendable (String) async -> RoomPrivacy
  private let account: @Sendable () async -> Account?
  private let now: @Sendable () -> ContinuousClock.Instant
  private let session: URLSession
  private var owner: String?
  private var signOuts = 0
  private var cache: [URL: Entry] = [:]
  private var cacheOrder: [URL] = []
  private var encryptedRooms: Set<String> = []
  private var pending: [URL: Pending] = [:]
  private let cardHeights = OSAllocatedUnfairLock(initialState: CardHeights())
  private let memoryWarnings: MemoryWarnings

  public init(authentication: MatrixAuthenticationRepository) {
    privacy = { roomId in
      guard let room = try? await authentication.clientProxy?.client.getRoom(roomId: roomId),
        let state = try? await room.latestEncryptionState()
      else { return .unknown }
      return switch state {
      case .notEncrypted: .open
      case .encrypted: .encrypted
      case .unknown: .unknown
      }
    }
    account = {
      guard let proxy = await authentication.clientProxy, let userId = try? proxy.userId,
        let signedIn = try? proxy.client.session(),
        let homeserver = URL(string: signedIn.homeserverUrl)
      else { return nil }
      return Account(homeserver: homeserver, userId: userId, accessToken: signedIn.accessToken)
    }
    now = { ContinuousClock.now }
    session = URLSession(configuration: Self.sessionConfiguration)
    memoryWarnings = MemoryWarnings()
    followMemoryWarnings()
  }

  init(
    session: URLSession, privacy: @escaping @Sendable (String) async -> RoomPrivacy,
    account: @escaping @Sendable () async -> Account?,
    now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
    notifications: NotificationCenter = .default
  ) {
    self.session = session
    self.privacy = privacy
    self.account = account
    self.now = now
    memoryWarnings = MemoryWarnings(notifications)
    followMemoryWarnings()
  }

  private nonisolated func followMemoryWarnings() {
    memoryWarnings.follow { [weak self] in
      guard let self else { return }
      Task { await self.trimMemory() }
    }
  }

  public nonisolated func cardHeight(of url: URL, inRoom roomId: String, width: Double) -> Double? {
    let key = CardKey(url: url, roomId: roomId, width: Int(width))
    return cardHeights.withLock { $0.heights[key] }
  }

  public nonisolated func noteCardHeight(
    _ height: Double, of url: URL, inRoom roomId: String, width: Double
  ) {
    let key = CardKey(url: url, roomId: roomId, width: Int(width))
    cardHeights.withLock { cards in
      if cards.heights.updateValue(height, forKey: key) == nil { cards.order.append(key) }
      if cards.order.count > Self.capacity {
        cards.heights[cards.order.removeFirst()] = nil
      }
    }
  }

  public func preview(of url: URL, inRoom roomId: String) async -> LinkPreview? {
    let signOutsBefore = signOuts
    let current = await account()
    guard signOuts == signOutsBefore else { return nil }
    adopt(current?.owner)
    guard let current else { return nil }
    if let entry = entry(for: url), entry.preview == nil { return nil }
    guard !encryptedRooms.contains(roomId) else { return nil }
    let room = await privacy(roomId)
    guard signOuts == signOutsBefore, owner == current.owner else { return nil }
    if room == .encrypted { encryptedRooms.insert(roomId) }
    guard room == .open, !Task.isCancelled else { return nil }
    if let entry = entry(for: url) { return entry.preview }
    let waiter = UUID()
    let task = join(url, as: current, waiter: waiter)
    return await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      Task { await self.leave(url, waiter: waiter) }
    }
  }

  public func forget() {
    signOuts += 1
    owner = nil
    empty()
  }

  func trimMemory() {
    cache = [:]
    cacheOrder = []
  }

  var cachedCount: Int { cache.count }

  func waiterCount(of url: URL) -> Int {
    pending[url]?.waiters.count ?? 0
  }

  private func adopt(_ next: String?) {
    guard owner != next else { return }
    if owner != nil { empty() }
    owner = next
  }

  private func empty() {
    for request in pending.values { request.task.cancel() }
    pending = [:]
    trimMemory()
    encryptedRooms = []
    cardHeights.withLock { $0 = CardHeights() }
  }

  private func entry(for url: URL) -> Entry? {
    guard let entry = cache[url], let index = cacheOrder.firstIndex(of: url) else { return nil }
    cacheOrder.remove(at: index)
    if case .failed(let time) = entry, time.duration(to: now()) >= Self.retryDelay {
      cache[url] = nil
      return nil
    }
    cacheOrder.append(url)
    return entry
  }

  private func join(_ url: URL, as account: Account, waiter: UUID) -> Task<LinkPreview?, Never> {
    if var running = pending[url] {
      running.waiters.insert(waiter)
      pending[url] = running
      return running.task
    }
    let task = Task { await load(url, as: account) }
    pending[url] = Pending(task: task, waiters: [waiter])
    return task
  }

  private func load(_ url: URL, as account: Account) async -> LinkPreview? {
    let answer = await fetch(url, as: account)
    guard !Task.isCancelled else { return nil }
    pending[url] = nil
    switch answer {
    case .answered(let preview):
      store(.answered(preview), for: url)
      return preview
    case .unavailable:
      store(.failed(now()), for: url)
      return nil
    }
  }

  private func store(_ entry: Entry, for url: URL) {
    if cache.updateValue(entry, forKey: url) == nil { cacheOrder.append(url) }
    if cacheOrder.count > Self.capacity { cache[cacheOrder.removeFirst()] = nil }
  }

  private func leave(_ url: URL, waiter: UUID) {
    guard pending[url]?.waiters.remove(waiter) != nil, pending[url]?.waiters.isEmpty == true
    else { return }
    pending.removeValue(forKey: url)?.task.cancel()
  }

  private func fetch(_ url: URL, as account: Account) async -> Answer {
    for path in ["_matrix/client/v1/media/preview_url", "_matrix/media/v3/preview_url"] {
      var endpoint = account.homeserver.appending(path: path)
      endpoint.append(queryItems: [URLQueryItem(name: "url", value: url.absoluteString)])
      var request = URLRequest(url: endpoint)
      request.setValue("Bearer \(account.accessToken)", forHTTPHeaderField: "Authorization")
      guard let (data, response) = try? await session.data(for: request),
        let status = (response as? HTTPURLResponse)?.statusCode
      else { return .unavailable }
      if status == 200 { return .answered(Self.preview(of: url, from: data)) }
      if status == 401 || status == 408 || status == 429 || status >= 500 { return .unavailable }
      guard status == 404 || status == 400 else { break }
    }
    return .answered(nil)
  }

  /// The Open Graph fields of a `preview_url` answer; `nil` when none of them is there.
  static func preview(of url: URL, from data: Data) -> LinkPreview? {
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return nil
    }
    func text(_ key: String) -> String? {
      guard let value = (object[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
        !value.isEmpty
      else { return nil }
      return value
    }
    var image: MediaReference?
    if let mxc = text("og:image"), mxc.hasPrefix("mxc://"),
      let source = try? MediaSource.fromUrl(url: mxc)
    {
      image = MediaReference(
        source: source.toJson(), mimeType: text("og:image:type") ?? "image/*",
        width: (object["og:image:width"] as? NSNumber)?.intValue,
        height: (object["og:image:height"] as? NSNumber)?.intValue)
    }
    let preview = LinkPreview(
      url: url, title: text("og:title"), description: text("og:description"),
      siteName: text("og:site_name"), image: image)
    return preview.isEmpty ? nil : preview
  }
}
