import Domain
import Foundation
import MatrixRustSDK

struct MeetingStateMark: Sendable, Equatable {
  let stateKey: String
  let eventId: String
}

struct MeetingStateMarks {
  private var list: [MeetingStateMark?] = []
  private var reported: [String: String] = [:]

  mutating func apply(_ batch: [ListDiff<MeetingStateMark?>]) -> [MeetingStateMark] {
    for diff in batch { diff.apply(to: &list) }
    var seen: Set<String> = []
    var changed: [MeetingStateMark] = []
    for case let mark? in list.reversed() where seen.insert(mark.stateKey).inserted {
      if reported.updateValue(mark.eventId, forKey: mark.stateKey) != mark.eventId {
        changed.append(mark)
      }
    }
    return changed
  }

  static func mark(_ item: MatrixRustSDK.TimelineItem) -> MeetingStateMark? {
    guard let event = item.asEvent(), case .eventId(let eventId) = event.eventOrTransactionId
    else { return nil }
    switch event.content {
    case .state(let stateKey, .custom(let type)) where type == MeetingCard.contentKey:
      return MeetingStateMark(stateKey: stateKey, eventId: eventId)
    case .failedToParseState(let type, let stateKey, _) where type == MeetingCard.contentKey:
      return MeetingStateMark(stateKey: stateKey, eventId: eventId)
    default:
      return nil
    }
  }
}
