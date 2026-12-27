import Foundation

@MainActor
public final class TimelineScrollMemory {
  public enum Position: Equatable, Sendable {
    case bottom
    case message(eventId: String, offset: Double = 0)
  }

  private var positions: [String: Position]
  private let save: @MainActor (Position, String) -> Void
  private let erase: @MainActor () -> Void
  private var isForgotten = false
  private var timedOut: [String: String] = [:]

  public init(
    positions: [String: Position] = [:],
    save: @escaping @MainActor (Position, String) -> Void = { _, _ in },
    erase: @escaping @MainActor () -> Void = {}
  ) {
    self.positions = positions
    self.save = save
    self.erase = erase
  }

  public func position(ofRoom roomId: String) -> Position? {
    positions[roomId]
  }

  public func remember(_ position: Position, ofRoom roomId: String) {
    guard !isForgotten else { return }
    positions[roomId] = position
    timedOut[roomId] = nil
    save(position, roomId)
  }

  func noteTimedOut(_ eventId: String, ofRoom roomId: String) {
    timedOut[roomId] = eventId
  }

  func clearTimedOut(ofRoom roomId: String) {
    timedOut[roomId] = nil
  }

  func hasTimedOut(_ eventId: String, ofRoom roomId: String) -> Bool {
    timedOut[roomId] == eventId
  }

  public func forget() {
    isForgotten = true
    timedOut = [:]
    positions = [:]
    erase()
  }

  public func reopen() {
    isForgotten = false
  }
}
