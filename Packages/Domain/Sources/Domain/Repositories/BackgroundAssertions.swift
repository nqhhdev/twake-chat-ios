public protocol BackgroundAssertions: Sendable {
  @MainActor func begin(_ name: String) -> @MainActor @Sendable () -> Void
}
