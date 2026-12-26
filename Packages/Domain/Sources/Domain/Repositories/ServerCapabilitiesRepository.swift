public protocol ServerCapabilitiesRepository: Sendable {
  func current() async -> ServerCapabilities
  func known() async -> ServerCapabilities?
  @discardableResult func refresh() async -> ServerCapabilities
}

extension ServerCapabilitiesRepository {
  public func known() async -> ServerCapabilities? { await current() }
}
