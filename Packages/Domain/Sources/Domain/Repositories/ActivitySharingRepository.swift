public protocol ActivitySharingRepository: Sendable {
  func sharesActivity() async -> Bool?
  func setSharesActivity(_ shares: Bool) async throws(SettingsError)
}
