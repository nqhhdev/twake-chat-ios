import Domain
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct TimelinePresenceTests {
  private func viewModel(_ details: FakeRoomDetailsRepository?) -> RoomViewModel {
    RoomViewModel(
      roomId: "!r", roomName: "Team", repository: FakeTimelineRepository(),
      media: FakeMediaRepository(), details: details)
  }

  @Test func theAuthorsAvatarShowsTheSamePresenceAsTheProfile() async {
    let details = FakeRoomDetailsRepository()
    details.presence = Presence(isOnline: true)
    let room = viewModel(details)
    #expect(room.presenceDot(of: "@bob:example.org") == nil)
    await room.refreshPresence(of: "@bob:example.org")
    #expect(room.presenceDot(of: "@bob:example.org") == .online)
    details.presence = Presence(isOnline: false, isAway: true)
    let later = ContinuousClock.now.advanced(by: .seconds(61))
    await room.refreshPresence(of: "@bob:example.org", now: later)
    #expect(room.presenceDot(of: "@bob:example.org") == .away)
  }

  @Test func presenceIsAskedOncePerMinuteForEachAuthor() async {
    let details = FakeRoomDetailsRepository()
    let room = viewModel(details)
    let now = ContinuousClock.now
    await room.refreshPresence(of: "@bob:example.org", now: now)
    await room.refreshPresence(of: "@bob:example.org", now: now.advanced(by: .seconds(30)))
    await room.refreshPresence(of: "@eve:example.org", now: now.advanced(by: .seconds(30)))
    #expect(details.presenceCalls == ["@bob:example.org", "@eve:example.org"])
  }

  @Test func withoutDetailsNoPresenceIsAsked() async {
    let room = viewModel(nil)
    await room.refreshPresence(of: "@bob:example.org")
    #expect(room.presenceDot(of: "@bob:example.org") == nil)
  }

  @Test func closingAndReopeningWithinAMinuteSendsNoNewPresenceRequest() async {
    let reads = Reads()
    let store = PresenceStore { userId in
      reads.add(userId)
      return .presence(Presence(isOnline: true))
    }
    let details = FakeRoomDetailsRepository()
    details.presenceStore = store
    let first = viewModel(details)
    let now = ContinuousClock.now
    await first.refreshPresence(of: "@bob:example.org", now: now)
    let reopened = viewModel(details)
    await reopened.refreshPresence(of: "@bob:example.org", now: now)
    #expect(reads.userIds == ["@bob:example.org"])
    #expect(reopened.presenceDot(of: "@bob:example.org") == .online)
  }
}

private final class Reads: @unchecked Sendable {
  private let lock = NSLock()
  private var ids: [String] = []

  func add(_ userId: String) { lock.withLock { ids.append(userId) } }

  var userIds: [String] { lock.withLock { ids } }
}
