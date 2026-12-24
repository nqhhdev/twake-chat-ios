public enum PersonTrust: Sendable, Equatable {
  case unknown
  case verified
  case notVerified
  case noKeys
}

public struct PersonVerificationRequest: Sendable, Equatable, Identifiable {
  public let userId: String
  public let displayName: String?
  public let flowId: String
  public var id: String { flowId }

  public init(userId: String, displayName: String?, flowId: String) {
    self.userId = userId
    self.displayName = displayName
    self.flowId = flowId
  }
}

@MainActor
public protocol PersonVerification: AnyObject, Sendable {
  var state: DeviceVerificationState { get }
  var personRequests: [PersonVerificationRequest] { get }
  func refreshState() async
  func trust(of userId: String) async -> PersonTrust
  func verify(userId: String) async
  func accept(_ request: PersonVerificationRequest) async
  func refuse(_ request: PersonVerificationRequest) async
  func ignore(_ request: PersonVerificationRequest)
}
