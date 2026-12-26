import Domain

extension RoomViewModel {
  func canAssociateMeeting(_ message: TimelineMessage) -> Bool {
    guard !isArchived, let card = message.meeting, let eventId = message.eventId else {
      return false
    }
    return meetingLinks?.allowsAssociating(card, eventId: eventId) ?? false
  }

  func loadMeetingLinks(for message: TimelineMessage) async {
    guard message.meeting != nil, let meetings = repository.roomMeetings else { return }
    meetingLinks = await meetings.meetingLinks(roomId: roomId)
  }

  func associateMeeting(_ message: TimelineMessage) async {
    guard let eventId = message.eventId, let meetings = repository.roomMeetings else { return }
    do {
      try await meetings.associateMeeting(eventId: eventId, roomId: roomId)
      meetingLinks = nil
      showToast(localized("Meeting associated with the room"))
    } catch RoomMeetingsError.duplicate {
      errorMessage = localized("This meeting is already associated with the room.")
    } catch {
      errorMessage = localized("Could not associate the meeting.")
    }
  }
}
