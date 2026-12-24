public protocol BackgroundAssertions: Sendable {
  @MainActor func begin(_ name: String) -> @MainActor @Sendable () -> Void
  @MainActor func begin(
    _ name: String, expired: @escaping @MainActor @Sendable () async -> Void
  ) -> @MainActor @Sendable () -> Void
}

extension BackgroundAssertions {
  @MainActor public func begin(
    _ name: String, expired: @escaping @MainActor @Sendable () async -> Void
  ) -> @MainActor @Sendable () -> Void {
    begin(name)
  }
}
