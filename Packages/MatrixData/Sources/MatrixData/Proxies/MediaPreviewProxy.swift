import Domain
import Foundation
import MatrixRustSDK

public actor MediaPreviewProxy: MediaPreviewRepository {
  private let authentication: MatrixAuthenticationRepository
  private var followers: [UUID: AsyncStream<Domain.MediaPreviewConfig>.Continuation] = [:]

  public init(authentication: MatrixAuthenticationRepository) {
    self.authentication = authentication
  }

  public nonisolated func lastKnown() -> Domain.MediaPreviewConfig {
    authentication.mediaPreviewCache.read() ?? .standard
  }

  public func changes() async -> AsyncStream<Domain.MediaPreviewConfig> {
    let id = UUID()
    let (stream, continuation) = AsyncStream<Domain.MediaPreviewConfig>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    followers[id] = continuation
    continuation.yield(lastKnown())
    let (events, eventsContinuation) = AsyncStream<Void>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    let client = await authentication.clientProxy?.client
    let handle = try? await client?.subscribeToMediaPreviewConfig(
      listener: MediaPreviewListener(events: eventsContinuation))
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
      Task { [weak self] in await self?.remove(id) }
    }
    return stream
  }

  public func setPreviews(_ previews: Domain.MediaPreviews) async throws(SettingsError) {
    try await change {
      try await $0.setMediaPreviewDisplayPolicy(policy: Self.policy(previews))
    } keeps: {
      $0.mediaPreviews.map(Self.previews) == previews
    } apply: {
      $0.previews = previews
    }
  }

  public func setShowsInviteAvatars(_ shows: Bool) async throws(SettingsError) {
    try await change {
      try await $0.setInviteAvatarsDisplayPolicy(policy: shows ? .on : .off)
    } keeps: {
      $0.inviteAvatars == (shows ? .on : .off)
    } apply: {
      $0.showsInviteAvatars = shows
    }
  }

  private func change(
    _ write: @Sendable (Client) async throws -> Void,
    keeps: (MatrixRustSDK.MediaPreviewConfig) -> Bool,
    apply: (inout Domain.MediaPreviewConfig) -> Void
  ) async throws(SettingsError) {
    guard let client = await authentication.clientProxy?.client else { throw .notSignedIn }
    do {
      try await write(client)
    } catch {
      DebugLog.failure("setMediaPreviewConfig", error)
      throw .requestFailed
    }
    if let effective = try? await client.fetchMediaPreviewConfig(), !keeps(effective) {
      throw .requestFailed
    }
    var config = lastKnown()
    apply(&config)
    publish(config)
  }

  private func refresh(from client: Client, to id: UUID) async {
    let previews = try? await client.getMediaPreviewDisplayPolicy()
    let avatars = try? await client.getInviteAvatarsDisplayPolicy()
    let config = Self.config(previews: previews, avatars: avatars, lastKnown: lastKnown())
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

  static func config(
    previews: MatrixRustSDK.MediaPreviews?, avatars: InviteAvatars?,
    lastKnown: Domain.MediaPreviewConfig
  ) -> Domain.MediaPreviewConfig {
    guard previews != nil || avatars != nil else { return lastKnown }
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

  static func policy(_ previews: Domain.MediaPreviews) -> MatrixRustSDK.MediaPreviews {
    switch previews {
    case .always: .on
    case .privateChats: .private
    case .never: .off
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
