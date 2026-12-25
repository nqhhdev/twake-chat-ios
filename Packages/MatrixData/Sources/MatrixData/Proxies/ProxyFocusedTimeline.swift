import Domain

protocol FocusSource: AnyObject, Sendable {
  func isOutsideThreads(_ eventId: String) async throws -> Bool
  func items() async throws -> AsyncStream<[Domain.TimelineItem]>
  func paginate(forwards: Bool) async throws -> Bool
  func stop() async
}

final class ProxyFocusedTimeline: Domain.FocusedTimeline {
  let items: AsyncStream<[Domain.TimelineItem]>
  private let source: any FocusSource

  private init(source: any FocusSource, items: AsyncStream<[Domain.TimelineItem]>) {
    self.source = source
    self.items = items
  }

  static func open(on eventId: String, source: any FocusSource) async throws
    -> ProxyFocusedTimeline
  {
    guard try await source.isOutsideThreads(eventId) else { throw TimelineError.requestFailed }
    return ProxyFocusedTimeline(source: source, items: try await source.items())
  }

  func loadOlder() async throws(TimelineError) -> Bool {
    try await paginate(forwards: false)
  }

  func loadNewer() async throws(TimelineError) -> Bool {
    try await paginate(forwards: true)
  }

  func close() async {
    await source.stop()
  }

  private func paginate(forwards: Bool) async throws(TimelineError) -> Bool {
    do {
      return try await source.paginate(forwards: forwards)
    } catch {
      throw TimelineProxy.failure("paginateFocused", error)
    }
  }
}
