import Domain
import Foundation
import MatrixRustSDK

/// `LinkPreviewRepository` on the homeserver's `preview_url` (authenticated media, `/_matrix/client/v1/media`, then
/// the older `/_matrix/media/v3` for a server that lacks it), called with the session's access token as
/// `DevicesProxy` does. Each link is asked once per launch. Nothing here logs: links are the user's.
public actor LinkPreviewProxy: LinkPreviewRepository {
  struct Account: Sendable {
    let homeserver: URL
    let accessToken: String
  }

  private struct Pending {
    let task: Task<LinkPreview?, Never>
    var waiters: Set<UUID>
  }

  private let isUnencrypted: @Sendable (String) async -> Bool
  private let account: @Sendable () async -> Account?
  private let session: URLSession
  private var cache: [URL: LinkPreview?] = [:]
  private var pending: [URL: Pending] = [:]

  public init(authentication: MatrixAuthenticationRepository) {
    isUnencrypted = { roomId in
      guard let room = try? await authentication.clientProxy?.client.getRoom(roomId: roomId)
      else { return false }
      return (try? await room.latestEncryptionState()) == .notEncrypted
    }
    account = {
      guard let signedIn = try? await authentication.clientProxy?.client.session(),
        let homeserver = URL(string: signedIn.homeserverUrl)
      else { return nil }
      return Account(homeserver: homeserver, accessToken: signedIn.accessToken)
    }
    session = .shared
  }

  init(
    session: URLSession, isUnencrypted: @escaping @Sendable (String) async -> Bool,
    account: @escaping @Sendable () async -> Account?
  ) {
    self.session = session
    self.isUnencrypted = isUnencrypted
    self.account = account
  }

  public func preview(of url: URL, inRoom roomId: String) async -> LinkPreview? {
    guard await isUnencrypted(roomId), !Task.isCancelled else { return nil }
    if let cached = cache[url] { return cached }
    let waiter = UUID()
    let task = join(url, waiter: waiter)
    return await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      Task { await self.leave(url, waiter: waiter) }
    }
  }

  private func join(_ url: URL, waiter: UUID) -> Task<LinkPreview?, Never> {
    if var running = pending[url] {
      running.waiters.insert(waiter)
      pending[url] = running
      return running.task
    }
    let task = Task { await load(url) }
    pending[url] = Pending(task: task, waiters: [waiter])
    return task
  }

  private func load(_ url: URL) async -> LinkPreview? {
    let preview = await fetch(url)
    guard !Task.isCancelled else { return nil }
    cache[url] = preview
    pending[url] = nil
    return preview
  }

  private func leave(_ url: URL, waiter: UUID) {
    guard pending[url]?.waiters.remove(waiter) != nil, pending[url]?.waiters.isEmpty == true
    else { return }
    pending.removeValue(forKey: url)?.task.cancel()
  }

  private func fetch(_ url: URL) async -> LinkPreview? {
    guard let signedIn = await account() else { return nil }
    for path in ["_matrix/client/v1/media/preview_url", "_matrix/media/v3/preview_url"] {
      var endpoint = signedIn.homeserver.appending(path: path)
      endpoint.append(queryItems: [URLQueryItem(name: "url", value: url.absoluteString)])
      var request = URLRequest(url: endpoint)
      request.setValue("Bearer \(signedIn.accessToken)", forHTTPHeaderField: "Authorization")
      guard let (data, response) = try? await session.data(for: request),
        let status = (response as? HTTPURLResponse)?.statusCode
      else { return nil }
      if status == 200 { return Self.preview(of: url, from: data) }
      // An unknown endpoint: try the older one; any other answer means no preview.
      guard status == 404 || status == 400 else { return nil }
    }
    return nil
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
