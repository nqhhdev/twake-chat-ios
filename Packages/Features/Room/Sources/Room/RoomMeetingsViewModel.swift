import Domain
import Foundation
import Observation

@MainActor @Observable
public final class RoomMeetingsViewModel {
  static let followLimit = 4

  var canManage = false
  public private(set) var loadFailed = false
  public private(set) var errorMessage: String?
  private var states: [RoomMeetingState] = []
  private var cards: [String: MeetingCard] = [:]

  @ObservationIgnored private let repository: any RoomMeetingsRepository
  @ObservationIgnored private let roomId: String
  @ObservationIgnored private let followers = Followers()
  @ObservationIgnored private var isLoaded = false
  @ObservationIgnored private var isLoading = false
  @ObservationIgnored private var kept: Set<String> = []
  @ObservationIgnored private var gone: Set<String> = []

  init(repository: any RoomMeetingsRepository, roomId: String) {
    self.repository = repository
    self.roomId = roomId
  }

  public var meetings: [RoomMeeting] {
    var shown: Set<String> = []
    return states.compactMap { state -> RoomMeeting? in
      let meeting =
        switch state.content {
        case .meeting(let card):
          RoomMeeting(stateKey: state.stateKey, card: card)
        case .pointer(let eventId):
          RoomMeeting(stateKey: state.stateKey, eventId: eventId, card: cards[eventId])
        }
      if let uid = meeting.card?.uid, !shown.insert(uid).inserted { return nil }
      return meeting
    }
  }

  public var showsSection: Bool { loadFailed || !states.isEmpty }

  public func load() async {
    guard !isLoaded, !isLoading else { return }
    isLoading = true
    defer { isLoading = false }
    guard let read = await repository.meetingStates(roomId: roomId) else {
      loadFailed = true
      return
    }
    for case .pointer(let eventId) in read.map(\.content) {
      guard let card = await repository.knownMeetingCard(eventId: eventId, roomId: roomId)
      else { continue }
      cards[eventId] = card
      kept.insert(eventId)
    }
    loadFailed = false
    isLoaded = true
    states = read
    await resolvePointers()
    followNewestUnresolved()
  }

  func calendarDraft(for meeting: RoomMeeting) -> CalendarEventDraft? {
    meeting.card.map { CalendarEventDraft(meeting: $0, roomId: roomId) }
  }

  public func refresh(_ meeting: RoomMeeting) async {
    guard let eventId = meeting.eventId, kept.remove(eventId) != nil else { return }
    switch await repository.rereadMeetingCard(eventId: eventId, roomId: roomId) {
    case .card(let card): cards[eventId] = card
    case .unavailable:
      cards[eventId] = nil
      gone.insert(eventId)
      followNewestUnresolved()
    case .undecrypted, .failed: break
    }
  }

  public func remove(_ meeting: RoomMeeting) async {
    errorMessage = nil
    let same = states.filter { state in
      if state.stateKey == meeting.stateKey { return true }
      guard let uid = meeting.card?.uid else { return false }
      return card(of: state)?.uid == uid
    }
    do {
      for state in same {
        try await repository.removeMeeting(stateKey: state.stateKey, roomId: roomId)
        states.removeAll { $0.stateKey == state.stateKey }
      }
    } catch {
      errorMessage = localized("Could not remove the meeting.")
    }
    followNewestUnresolved()
  }

  private func card(of state: RoomMeetingState) -> MeetingCard? {
    switch state.content {
    case .meeting(let card): card
    case .pointer(let eventId): cards[eventId]
    }
  }

  private var pointers: [String] {
    states.compactMap { state in
      if case .pointer(let eventId) = state.content { eventId } else { nil }
    }
  }

  private func resolvePointers() async {
    await withTaskGroup(of: (String, MeetingRead).self) { group in
      for eventId in pointers where cards[eventId] == nil {
        group.addTask { [repository, roomId] in
          (eventId, await repository.readMeeting(eventId: eventId, roomId: roomId))
        }
      }
      for await (eventId, read) in group {
        if let card = read.card { cards[eventId] = card }
        if read == .unavailable { gone.insert(eventId) }
      }
    }
  }

  private func followNewestUnresolved() {
    let unresolved = pointers.filter { cards[$0] == nil && !gone.contains($0) }
    let wanted = Array(unresolved.prefix(Self.followLimit))
    for eventId in followers.tasks.keys where !wanted.contains(eventId) {
      followers.tasks.removeValue(forKey: eventId)?.cancel()
    }
    for eventId in wanted where followers.tasks[eventId] == nil {
      followers.tasks[eventId] = Task { [weak self, repository, roomId] in
        for await read in await repository.followMeeting(eventId: eventId, roomId: roomId) {
          guard !Task.isCancelled, let self else { return }
          if let card = read.card {
            cards[eventId] = card
          } else if read == .unavailable {
            gone.insert(eventId)
          } else {
            continue
          }
          followNewestUnresolved()
          return
        }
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
