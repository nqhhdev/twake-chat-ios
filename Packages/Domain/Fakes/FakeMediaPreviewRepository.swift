import Domain
import Foundation

public final class FakeMediaPreviewRepository: MediaPreviewRepository, @unchecked Sendable {
  private let lock = NSLock()
  private var config: MediaPreviewConfig?
  private var followers: [UUID: AsyncStream<MediaPreviewConfig>.Continuation] = [:]
  private var refusal: SettingsError?

  public init(_ config: MediaPreviewConfig? = .standard) {
    self.config = config
  }

  public var followerCount: Int { lock.withLock { followers.count } }

  public func refuse(with error: SettingsError = .requestFailed) {
    lock.withLock { refusal = error }
  }

  public func lastKnown() -> MediaPreviewConfig? { lock.withLock { config } }

  public func changes() async -> AsyncStream<MediaPreviewConfig> {
    let id = UUID()
    let (stream, continuation) = AsyncStream<MediaPreviewConfig>.makeStream()
    lock.withLock {
      followers[id] = continuation
      if let config { continuation.yield(config) }
    }
    continuation.onTermination = { [weak self] _ in
      guard let self else { return }
      _ = self.lock.withLock { self.followers.removeValue(forKey: id) }
    }
    return stream
  }

  public func change(to new: MediaPreviewConfig) {
    let waiting = lock.withLock {
      config = new
      return Array(followers.values)
    }
    for follower in waiting { follower.yield(new) }
  }

  public func setPreviews(_ previews: MediaPreviews) async throws(SettingsError) {
    try apply { $0.previews = previews }
  }

  public func setShowsInviteAvatars(_ shows: Bool) async throws(SettingsError) {
    try apply { $0.showsInviteAvatars = shows }
  }

  private func apply(_ edit: (inout MediaPreviewConfig) -> Void) throws(SettingsError) {
    if let refusal = lock.withLock({ refusal }) { throw refusal }
    var new = lastKnown() ?? .standard
    edit(&new)
    change(to: new)
  }
}
