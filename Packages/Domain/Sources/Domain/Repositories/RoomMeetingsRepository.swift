import Foundation

public enum RoomMeetingsError: Error, Equatable {
  case notAllowed
  case duplicate
  case unavailable
}

public protocol RoomMeetingsRepository: Sendable {
  func meetingStates(roomId: String) async -> [RoomMeetingState]?
  func knownMeetingStates(roomId: String) async -> [RoomMeetingState]
  func knownMeetingCard(eventId: String, roomId: String) async -> MeetingCard?
  func currentMeetingCard(eventId: String, roomId: String) async -> MeetingCard?
  func rereadMeetingCard(eventId: String, roomId: String) async -> MeetingRead
  func meetingCard(eventId: String, roomId: String) async -> AsyncStream<MeetingCard?>
  func canManageMeetings(roomId: String) async -> Bool
  func associateMeeting(eventId: String, roomId: String) async throws(RoomMeetingsError)
  func removeMeeting(stateKey: String, roomId: String) async throws(RoomMeetingsError)
}

extension RoomMeetingsRepository {
  public func knownMeetingLinks(roomId: String) async -> RoomMeetingLinks {
    let states = await knownMeetingStates(roomId: roomId)
    var cards: [String: MeetingCard] = [:]
    for case .pointer(let eventId) in states.map(\.content) {
      cards[eventId] = await knownMeetingCard(eventId: eventId, roomId: roomId)
    }
    return RoomMeetingLinks(states: states, cards: cards)
  }

  public func requireNotAssociated(_ card: MeetingCard, eventId: String, roomId: String)
    async throws(RoomMeetingsError)
  {
    guard let states = await meetingStates(roomId: roomId) else { throw .unavailable }
    let pointers = states.compactMap { state -> String? in
      if case .pointer(let pointer) = state.content { pointer } else { nil }
    }
    let cards = await meetingCards(eventIds: pointers, roomId: roomId)
    let links = RoomMeetingLinks(states: states, cards: cards)
    guard links.allowsAssociating(card, eventId: eventId) else { throw .duplicate }
  }

  private func meetingCards(eventIds: [String], roomId: String) async -> [String: MeetingCard] {
    await withTaskGroup(of: (String, MeetingCard?).self) { group in
      for eventId in eventIds {
        group.addTask {
          (eventId, await currentMeetingCard(eventId: eventId, roomId: roomId))
        }
      }
      var cards: [String: MeetingCard] = [:]
      for await (eventId, card) in group { cards[eventId] = card }
      return cards
    }
  }
}
