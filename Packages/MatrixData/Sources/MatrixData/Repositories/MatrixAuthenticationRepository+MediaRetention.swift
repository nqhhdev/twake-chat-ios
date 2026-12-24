import Domain
import MatrixRustSDK

typealias MediaPolicyApplier = @Sendable (ClientProxy, MediaRetentionPolicy) async throws -> Void

extension MatrixAuthenticationRepository {
  static let applyToClient: MediaPolicyApplier = { proxy, policy in
    try await proxy.client.setMediaRetentionPolicy(policy: policy)
  }

  func mediaRetention() -> MediaRetention? {
    guard let userId = try? clientProxy?.userId else { return nil }
    return retentionSettings.retention(for: userId)
  }

  func setMediaRetention(_ retention: MediaRetention) async throws(SettingsError) {
    guard let proxy = clientProxy, let userId = try? proxy.userId else { throw .notSignedIn }
    do {
      try await applyMediaPolicy(proxy, MediaRetentionSettings.policy(retention))
    } catch {
      DebugLog.failure("setMediaRetentionPolicy", error)
      throw .requestFailed
    }
    retentionSettings.save(retention, for: userId)
  }

  func applyStoredMediaRetention(to proxy: ClientProxy) async {
    guard appliesMediaRetention, let userId = try? proxy.userId else { return }
    let policy = MediaRetentionSettings.policy(retentionSettings.retention(for: userId))
    do {
      try await applyMediaPolicy(proxy, policy)
    } catch {
      DebugLog.failure("setMediaRetentionPolicy", error)
    }
  }
}
