import AppShared
import Domain
import Foundation
import Testing

@testable import MatrixData

struct MeetingCardMemoryTests {
  @Test(.timeLimit(.minutes(1))) func aMemoryWarningEmptiesTheCache() async {
    let notifications = NotificationCenter()
    let memory = MeetingCardMemory(notifications)
    let card = MeetingCard(
      title: "x",
      schedule: .timed(
        start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 60)))
    await memory.cards.keep(card, eventId: "$a", roomId: "!r")
    await memory.cards.keep(
      [RoomMeetingState(stateKey: "k", content: .meeting(card))], roomId: "!r")
    #expect(await memory.cards.count == 2)

    notifications.post(name: MemoryWarnings.name, object: nil)

    while await memory.cards.count != 0 { await Task.yield() }
  }
}
