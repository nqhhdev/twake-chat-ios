@MainActor
public protocol SendContinuing: AnyObject, Sendable {
  func begin(bytes: Int?) -> (any ContinuedSend)?
}

@MainActor
public protocol ContinuedSend: AnyObject, Sendable {
  func compressed(_ fraction: Double)
  func uploaded(_ fraction: Double)
  func abandon()
}
