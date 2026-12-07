import Domain
import Foundation

public struct ElementCallAvailability: CallAvailabilitySource {
  private let discovery: ElementCallDiscovery

  public init(session: URLSession = .shared) {
    discovery = ElementCallDiscovery(session: session)
  }

  public func availability(forUserId userId: String) async -> CallAvailability {
    await discovery.availability(forUserId: userId)
  }
}
