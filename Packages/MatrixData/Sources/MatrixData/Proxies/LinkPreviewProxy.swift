import Domain
import Foundation
import MatrixRustSDK

public actor LinkPreviewProxy: LinkPreviewRepository {
  static let capacity = 200
  static let retryDelay = Duration.seconds(60)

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

  private struct Pending {
    let task: Task<LinkPreview?, Never>
    var waiters: Set<UUID>
  }

  private enum Answer {
    case answered(LinkPreview?)
    case unavailable
  }

  private let isUnencrypted: @Sendable (String) async -> Bool
  private let account: @Sendable () async -> Account?
  private let now: @Sendable () -> ContinuousClock.Instant
  private let session: URLSession
  private var owner: String?
  private var signOuts = 0
  private var cache: [URL: LinkPreview?] = [:]
  private var cacheOrder: [URL] = []
  private var failedAt: [URL: ContinuousClock.Instant] = [:]
  private var pending: [URL: Pending] = [:]

  public init(authentication: MatrixAuthenticationRepository) {
    isUnencrypted = { roomId in
      guard let room = try? await authentication.clientProxy?.client.getRoom(roomId: roomId)
      else { return false }
      return (try? await room.latestEncryptionState()) == .notEncrypted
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
  }

  init(
    session: URLSession, isUnencrypted: @escaping @Sendable (String) async -> Bool,
    account: @escaping @Sendable () async -> Account?,
    now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
  ) {
    self.session = session
    self.isUnencrypted = isUnencrypted
    self.account = account
    self.now = now
  }

  public func preview(of url: URL, inRoom roomId: String) async -> LinkPreview? {
    let signOutsBefore = signOuts
    let current = await account()
    guard signOuts == signOutsBefore else { return nil }
    adopt(current?.owner)
    guard let current, await isUnencrypted(roomId), signOuts == signOutsBefore,
      owner == current.owner, !Task.isCancelled
    else { return nil }
    if let cached = cache[url] { return cached }
    if let failed = failedAt[url], failed.duration(to: now()) < Self.retryDelay { return nil }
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
    cache = [:]
    cacheOrder = []
    failedAt = [:]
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
      store(preview, for: url)
      return preview
    case .unavailable:
      noteFailure(of: url)
      return nil
    }
  }

  private func store(_ preview: LinkPreview?, for url: URL) {
    failedAt[url] = nil
    cache[url] = preview
    cacheOrder.append(url)
    if cacheOrder.count > Self.capacity { cache.removeValue(forKey: cacheOrder.removeFirst()) }
  }

  private func noteFailure(of url: URL) {
    let time = now()
    failedAt = failedAt.filter { $0.value.duration(to: time) < Self.retryDelay }
    failedAt[url] = time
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
      if status == 408 || status == 429 || status >= 500 { return .unavailable }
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
