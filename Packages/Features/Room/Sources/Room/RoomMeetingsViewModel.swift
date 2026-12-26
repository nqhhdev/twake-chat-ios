import Domain
import Foundation
import Observation

@MainActor @Observable
public final class RoomMeetingsViewModel {
  public private(set) var canManage = false
  public private(set) var errorMessage: String?
  private var states: [RoomMeetingState] = []
  private var cards: [String: MeetingCard] = [:]

  @ObservationIgnored private let repository: any RoomMeetingsRepository
  @ObservationIgnored private let roomId: String
  @ObservationIgnored private let followers = Followers()
  @ObservationIgnored private var loads = 0

  init(repository: any RoomMeetingsRepository, roomId: String) {
    self.repository = repository
    self.roomId = roomId
  }

  public var meetings: [RoomMeeting] {
    states.map { state in
      switch state.content {
      case .meeting(let card):
        RoomMeeting(stateKey: state.stateKey, card: card)
      case .pointer(let eventId):
        RoomMeeting(stateKey: state.stateKey, eventId: eventId, card: cards[eventId])
      }
    }
  }

  public func load() async {
    loads += 1
    let load = loads
    let canManage = await repository.canManageMeetings(roomId: roomId)
    let read = await repository.meetingStates(roomId: roomId)
    guard load == loads else { return }
    self.canManage = canManage
    guard let read else { return }
    states = read
    followPointers()
  }

  public func remove(_ meeting: RoomMeeting) async {
    errorMessage = nil
    do {
      try await repository.removeMeeting(stateKey: meeting.stateKey, roomId: roomId)
      loads += 1
      states.removeAll { $0.stateKey == meeting.stateKey }
      followPointers()
    } catch {
      errorMessage = localized("Could not remove the meeting.")
    }
  }

  private func followPointers() {
    var wanted: Set<String> = []
    for state in states {
      if case .pointer(let eventId) = state.content { wanted.insert(eventId) }
    }
    for eventId in followers.tasks.keys where !wanted.contains(eventId) {
      followers.tasks.removeValue(forKey: eventId)?.cancel()
      cards[eventId] = nil
    }
    for eventId in wanted where followers.tasks[eventId] == nil {
      followers.tasks[eventId] = Task { [weak self, repository, roomId] in
        for await card in await repository.meetingCard(eventId: eventId, roomId: roomId) {
          guard !Task.isCancelled, let self else { return }
          cards[eventId] = card
        }
        if !Task.isCancelled { self?.followers.tasks[eventId] = nil }
      }
    }
  }
}

private final class Followers {
  var tasks: [String: Task<Void, Never>] = [:]

  deinit {
    for task in tasks.values { task.cancel() }
  }
}
