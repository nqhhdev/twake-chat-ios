import Domain

extension RoomViewModel {
  func canAssociateMeeting(_ message: TimelineMessage) -> Bool {
    guard canManageMeetings, !isArchived, let card = message.meeting,
      let eventId = message.eventId
    else { return false }
    return meetingLinks.allowsAssociating(card, eventId: eventId)
  }

  func addToCalendar(_ message: TimelineMessage) {
    calendarDraft = message.meeting.map { CalendarEventDraft(meeting: $0, roomId: roomId) }
  }

  func loadMeetingLinks(for message: TimelineMessage) async {
    guard message.meeting != nil, let meetings = repository.roomMeetings else { return }
    meetingLinks = await meetings.knownMeetingLinks(roomId: roomId)
  }

  func associateMeeting(_ message: TimelineMessage) async {
    guard let eventId = message.eventId, let meetings = repository.roomMeetings else { return }
    do {
      try await meetings.associateMeeting(eventId: eventId, roomId: roomId)
      showToast(localized("Meeting associated with the room"))
    } catch RoomMeetingsError.duplicate {
      errorMessage = localized("This meeting is already associated with the room.")
    } catch {
      errorMessage = localized("Could not associate the meeting.")
    }
  }
}
