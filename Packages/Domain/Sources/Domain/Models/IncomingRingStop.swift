import Foundation

public enum IncomingRingSignal: Sendable, Equatable {
  case snapshot(RoomCallState)
  case update(RoomCallState)
  case stopRing
  case answeredElsewhere
  case declinedElsewhere
}

public struct IncomingRingWatch: Sendable {
  public let signals: AsyncStream<IncomingRingSignal>
  private let stop: @Sendable () -> Void

  public init(signals: AsyncStream<IncomingRingSignal>, stop: @escaping @Sendable () -> Void) {
    self.signals = signals
    self.stop = stop
  }

  public func cancel() { stop() }
}

public enum IncomingRingStop {
  public static func apply(sawCall: Bool, signal: IncomingRingSignal) -> (
    sawCall: Bool, end: CallRingEnd?
  ) {
    switch signal {
    case .stopRing:
      return (sawCall, .remoteEnded)
    case .answeredElsewhere:
      return (sawCall, .answeredElsewhere)
    case .declinedElsewhere:
      return (sawCall, .declinedElsewhere)
    case .snapshot(let state):
      return (sawCall || state.isActive, nil)
    case .update(let state):
      if sawCall && !state.isActive { return (false, .remoteEnded) }
      return (sawCall || state.isActive, nil)
    }
  }

  public static func isStopRing(type: String, contentJSON: String, ringEventId: String) -> Bool {
    guard
      let object = try? JSONSerialization.jsonObject(with: Data(contentJSON.utf8)) as? [String: Any]
    else { return false }
    if inviteTypes.contains(type) { return isWithdrawal(object) }
    guard notificationTypes.contains(type) else { return false }
    if isWithdrawal(object) { return true }
    guard let lifetime = object["lifetime"] as? NSNumber, lifetime.doubleValue == 0 else {
      return false
    }
    let related = (object["m.relates_to"] as? [String: Any])?["event_id"] as? String
    return related == nil || related == ringEventId
  }

  private static let notificationTypes: Set<String> = [
    "m.rtc.notification", "org.matrix.msc4075.rtc.notification",
  ]
  private static let inviteTypes: Set<String> = [
    "m.rtc.invite", "org.matrix.msc4075.rtc.invite",
  ]
  private static let stickyKeys: Set<String> = ["sticky_key", "msc4354_sticky_key"]

  private static func isWithdrawal(_ object: [String: Any]) -> Bool {
    object.keys.allSatisfy { stickyKeys.contains($0) }
  }
}
