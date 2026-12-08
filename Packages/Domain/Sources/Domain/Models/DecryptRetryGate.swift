public struct DecryptRetryGate: Sendable, Equatable {
  public private(set) var settled = false

  public init() {}

  public mutating func claim() -> Bool {
    guard !settled else { return false }
    settled = true
    return true
  }

  public mutating func keysArrived() {
    settled = false
  }
}
