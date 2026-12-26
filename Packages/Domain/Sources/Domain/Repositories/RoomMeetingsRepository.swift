import Foundation

public enum RoomMeetingsError: Error, Equatable {
  case notAllowed
  case duplicate
  case unavailable
}

public protocol RoomMeetingsRepository: Sendable {
  func meetingStates(roomId: String) async -> [RoomMeetingState]?
  func meetingCard(eventId: String, roomId: String) async -> AsyncStream<MeetingCard?>
  func currentMeetingCard(eventId: String, roomId: String) async -> MeetingCard?
  func canManageMeetings(roomId: String) async -> Bool
  func associateMeeting(eventId: String, roomId: String) async throws(RoomMeetingsError)
  func removeMeeting(stateKey: String, roomId: String) async throws(RoomMeetingsError)
}

extension RoomMeetingsRepository {
  public func meetingLinks(roomId: String) async -> RoomMeetingLinks {
    guard await canManageMeetings(roomId: roomId), let states = await meetingStates(roomId: roomId)
    else { return RoomMeetingLinks(canManage: false) }
    return await meetingLinks(of: states, roomId: roomId)
  }

  public func meetingLinks(of states: [RoomMeetingState], roomId: String) async
    -> RoomMeetingLinks
  {
    var eventIds: Set<String> = []
    var uids: Set<String> = []
    for state in states {
      switch state.content {
      case .meeting(let card):
        if let uid = card.uid { uids.insert(uid) }
      case .pointer(let eventId):
        eventIds.insert(eventId)
        let card = await currentMeetingCard(eventId: eventId, roomId: roomId)
        if let uid = card?.uid { uids.insert(uid) }
      }
    }
    return RoomMeetingLinks(canManage: true, eventIds: eventIds, uids: uids)
  }
}
