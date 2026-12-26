import Domain
import Foundation

extension RoomStateStore {
  func refreshMeetings(
    _ marks: [MeetingStateMark], accountId: String, roomId: String, request: URLRequest,
    cards: MeetingCards
  ) async {
    let key = accountId + "\u{1e}" + roomId
    for mark in marks { waitingMarks[key, default: [:]][mark.stateKey] = mark.eventId }
    guard refreshingMeetings.insert(key).inserted else { return }
    defer { refreshingMeetings.remove(key) }
    while let waiting = waitingMarks.removeValue(forKey: key) {
      await apply(
        Set(waiting.values), accountId: accountId, roomId: roomId, request: request, cards: cards)
    }
  }

  private func apply(
    _ eventIds: Set<String>, accountId: String, roomId: String, request: URLRequest,
    cards: MeetingCards
  ) async {
    let held = cached(accountId: accountId, roomId: roomId)
    let isReadAfterTheEvents = held == nil && !isReading(accountId: accountId, roomId: roomId)
    var state = held
    if state == nil {
      state = await read(accountId: accountId, roomId: roomId, request: request)
    }
    if !isReadAfterTheEvents, let known = state, !known.holds(eventIds) {
      invalidate(accountId: accountId, roomId: roomId)
      state = await read(accountId: accountId, roomId: roomId, request: request)
    }
    guard let state else { return }
    await cards.keep(
      RoomMeetingState.read(events: state.events), roomId: roomId, order: state.order)
  }
}

extension RoomStateEvents {
  fileprivate func holds(_ eventIds: Set<String>) -> Bool {
    eventIds.isSubset(of: events.compactMap { $0["event_id"] as? String })
  }
}
