public protocol MediaPreviewRepository: Sendable {
  func lastKnown() -> MediaPreviewConfig?

  func changes() async -> AsyncStream<MediaPreviewConfig>

  func setPreviews(_ previews: MediaPreviews) async throws(SettingsError)

  func setShowsInviteAvatars(_ shows: Bool) async throws(SettingsError)
}
