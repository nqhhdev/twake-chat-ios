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
    accepted: @Sendable () async -> [String]
  ) async -> IdentityServerStatus {
    if let known { return known }
    guard let policies = try? await policies(fetch) else { return .unavailable }
    let urls = await accepted()
    let status: IdentityServerStatus =
      policies.allSatisfy { urls.contains($0.url.absoluteString) }
      ? .ready : .needsConsent(server: server, policies: policies)
    known = status
    return status
  }

  func wereAccepted() {
    known = .ready
  }

  func forget() {
    fetched = nil
    known = nil
  }
}
