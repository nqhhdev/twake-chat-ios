public struct MeetingReminderRoomState: Sendable, Equatable {
  public let isLeft: Bool
  public let isMuted: Bool

  public init(isLeft: Bool = false, isMuted: Bool = false) {
    self.isLeft = isLeft
    self.isMuted = isMuted
  }
}

public protocol MeetingReminderRepository: Sendable {
  func meetingUpdates() async -> AsyncStream<String>
  func knownRoomMeetings(roomId: String) async -> [RoomMeeting]?
  func reminderRoomState(roomId: String) async -> MeetingReminderRoomState
}
