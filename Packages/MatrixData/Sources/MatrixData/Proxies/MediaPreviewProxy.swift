import Domain
import Foundation
import MatrixRustSDK

public actor MediaPreviewProxy: MediaPreviewRepository {
  private let authentication: MatrixAuthenticationRepository
  private var followers: [UUID: AsyncStream<Domain.MediaPreviewConfig>.Continuation] = [:]
  private var pending = PendingMediaPreview()
  private let writer = MediaPreviewWriter()

  public init(authentication: MatrixAuthenticationRepository) {
    self.authentication = authentication
  }

  public nonisolated func lastKnown() -> Domain.MediaPreviewConfig? {
    authentication.mediaPreviewCache.read()
  }

  public func changes() async -> AsyncStream<Domain.MediaPreviewConfig> {
    let id = UUID()
    let (stream, continuation) = AsyncStream<Domain.MediaPreviewConfig>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    followers[id] = continuation
    let known = lastKnown()
    if let known { continuation.yield(known) }
    let (events, eventsContinuation) = AsyncStream<Void>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    let client = await authentication.clientProxy?.client
    let handle = try? await client?.subscribeToMediaPreviewConfig(
      listener: MediaPreviewListener(events: eventsContinuation))
    let asking =
      known == nil
      ? Task { [weak self] in
        guard let client else { return }
        await self?.ask(client, for: id)
      } : nil
    if client == nil, known == nil { continuation.yield(.standard) }
    let following = Task { [weak self] in
      for await _ in events {
        guard let client else { continue }
        await self?.refresh(from: client, to: id)
      }
    }
    continuation.onTermination = { [weak self] _ in
      handle?.cancel()
      eventsContinuation.finish()
      following.cancel()
      asking?.cancel()
      Task { [weak self] in await self?.remove(id) }
    }
    return stream
  }

  public func setPreviews(_ previews: Domain.MediaPreviews) async throws(SettingsError) {
    try await change(.previews(previews))
  }

  public func setShowsInviteAvatars(_ shows: Bool) async throws(SettingsError) {
    try await change(.inviteAvatars(shows))
  }

  public func forget() {
    pending.release()
  }

  private func change(_ change: MediaPreviewChange) async throws(SettingsError) {
    guard let client = await authentication.clientProxy?.client,
      let userId = try? client.userId()
    else { throw .notSignedIn }
    try await writer.write(change, to: HomeserverMediaPreviewAccount(client: client))
    guard await isSignedIn(userId) else { return }
    var config = lastKnown() ?? .standard
    change.apply(to: &config)
    pending.hold(config, account: userId)
    publish(config)
  }

  private func isSignedIn(_ userId: String) async -> Bool {
    let current = await authentication.clientProxy?.client
    return (try? current?.userId()) == userId
  }

  private func ask(_ client: Client, for id: UUID) async {
    let answer = try? await MediaPreviewDocument.current(
      in: HomeserverMediaPreviewAccount(client: client))
    if let known = lastKnown() {
      followers[id]?.yield(known)
    } else if let answer {
      publish(answer)
    } else {
      followers[id]?.yield(.standard)
    }
  }

  private func stored(in client: Client) async -> Domain.MediaPreviewConfig? {
    let previews = try? await client.getMediaPreviewDisplayPolicy()
    let avatars = try? await client.getInviteAvatarsDisplayPolicy()
    return Self.config(previews: previews, avatars: avatars)
  }

  private func refresh(from client: Client, to id: UUID) async {
    let read = await stored(in: client)
    guard let userId = try? client.userId(), await isSignedIn(userId) else { return }
    let config: Domain.MediaPreviewConfig?
    switch pending.resolve(read, account: userId) {
    case .use(let value):
      config = value
    case .askServer(let held):
      let answer = try? await MediaPreviewDocument.current(
        in: HomeserverMediaPreviewAccount(client: client))
      config = pending.answered(answer, asked: held, account: userId)
    }
    guard let config, await isSignedIn(userId) else { return }
    authentication.mediaPreviewCache.write(config)
    followers[id]?.yield(config)
  }

  private func publish(_ config: Domain.MediaPreviewConfig) {
    authentication.mediaPreviewCache.write(config)
    for continuation in followers.values { continuation.yield(config) }
  }

  private func remove(_ id: UUID) {
    followers[id] = nil
  }

  static func config(previews: MatrixRustSDK.MediaPreviews?, avatars: InviteAvatars?)
    -> Domain.MediaPreviewConfig?
  {
    guard previews != nil || avatars != nil else { return nil }
    return Domain.MediaPreviewConfig(
      previews: previews.map(Self.previews) ?? Domain.MediaPreviewConfig.standard.previews,
      showsInviteAvatars: avatars != .off)
  }

  static func previews(_ policy: MatrixRustSDK.MediaPreviews) -> Domain.MediaPreviews {
    switch policy {
    case .on: .always
    case .private: .privateChats
    case .off: .never
    }
  }
}

private final class MediaPreviewListener: MediaPreviewConfigListener {
  private let events: AsyncStream<Void>.Continuation

  init(events: AsyncStream<Void>.Continuation) {
    self.events = events
  }

  func onChange(mediaPreviewConfig: MatrixRustSDK.MediaPreviewConfig?) {
    events.yield()
  }
}
