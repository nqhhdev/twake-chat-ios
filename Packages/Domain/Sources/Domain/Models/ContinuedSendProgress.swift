import Foundation

public struct ContinuedSendProgress: Sendable {
  public static let minimumBytes = 10 * 1024 * 1024
  public static let units: Int64 = 1000
  static let compressionShare = 0.3

  private struct Send {
    let weight: Double
    var compressed = 0.0
    var uploaded = 0.0

    var fraction: Double {
      uploaded > 0
        ? ContinuedSendProgress.compressionShare
          + (1 - ContinuedSendProgress.compressionShare) * uploaded
        : ContinuedSendProgress.compressionShare * compressed
    }
  }

  private var sends: [UUID: Send] = [:]
  public private(set) var completed: Int64 = 0

  public init() {}

  public static func isBig(bytes: Int?) -> Bool { (bytes ?? 0) >= minimumBytes }

  public mutating func add(bytes: Int) -> UUID {
    let id = UUID()
    sends[id] = Send(weight: Double(max(bytes, 1)))
    return id
  }

  public mutating func compressed(_ id: UUID, _ fraction: Double) {
    sends[id]?.compressed = min(max(fraction, 0), 1)
    advance()
  }

  public mutating func uploaded(_ id: UUID, _ fraction: Double) {
    sends[id]?.uploaded = min(max(fraction, 0), 1)
    advance()
  }

  public mutating func remove(_ id: UUID) {
    sends[id] = nil
    advance()
  }

  private mutating func advance() {
    let total = sends.values.reduce(0) { $0 + $1.weight }
    guard total > 0 else { return }
    let done = sends.values.reduce(0) { $0 + $1.weight * $1.fraction }
    completed = max(completed, Int64((done / total * Double(Self.units)).rounded()))
  }
}
