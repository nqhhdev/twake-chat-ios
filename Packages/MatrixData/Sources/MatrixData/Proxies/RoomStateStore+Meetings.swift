import Domain
import Foundation

extension RoomStateStore {
  func refreshMeetings(
    accountId: String, roomId: String, request: URLRequest, cards: MeetingCards
  ) async {
    invalidate(accountId: accountId, roomId: roomId)
    guard let state = await read(accountId: accountId, roomId: roomId, request: request)
    else { return }
    await cards.keep(RoomMeetingState.read(events: state.events), roomId: roomId)
  }
}
