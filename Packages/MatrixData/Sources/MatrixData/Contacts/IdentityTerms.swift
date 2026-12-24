import Domain

actor IdentityTerms {
  private var fetched: [IdentityPolicy]?
  private var known: IdentityServerStatus?

  func policies(
    _ fetch: @Sendable () async throws(IdentityError) -> [IdentityPolicy]
  ) async throws(IdentityError) -> [IdentityPolicy] {
    if let fetched { return fetched }
    let policies = try await fetch()
    fetched = policies
    return policies
  }

  func status(
    server: String, fetch: @Sendable () async throws(IdentityError) -> [IdentityPolicy],
    accepted: @Sendable () async -> [String]?
  ) async -> IdentityServerStatus {
    if let known { return known }
    guard let policies = try? await policies(fetch), let urls = await accepted() else {
      return .unavailable
    }
    guard policies.allSatisfy({ urls.contains($0.url.absoluteString) }) else {
      return .needsConsent(server: server, policies: policies)
    }
    known = .ready
    return .ready
  }

  func wereAccepted() {
    known = .ready
  }

  func forget() {
    fetched = nil
    known = nil
  }
}
