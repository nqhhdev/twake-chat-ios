import Domain
import Foundation
import Testing

@testable import Room

struct IncomingCallLifecycleTests {
  private func ring(_ roomId: String) -> CallRing {
    CallRing(
      roomId: roomId, eventId: "$\(roomId)", roomName: "Team", isVoice: false,
      expiresAt: Date(timeIntervalSince1970: 1_800_000_000))
  }

  @Test func aJoinTakesTheAnswerOfItsRoomOnly() {
    var lifecycle = IncomingCallLifecycle()
    let system = UUID()
    let app = UUID()
    lifecycle.answer(system, ring: ring("!a"))
    #expect(lifecycle.join(app, roomId: "!b") == nil)
    #expect(lifecycle.join(app, roomId: "!a") == system)
    #expect(lifecycle.systemId(for: app) == system)
    #expect(lifecycle.appId(for: system) == app)
    #expect(lifecycle.isAnswered(app))
    #expect(!lifecycle.isAwaitingJoin)
    lifecycle.end(app)
    #expect(lifecycle.systemId(for: app) == app)
  }

  @Test func abandoningOneAnswerKeepsTheOther() {
    var lifecycle = IncomingCallLifecycle()
    let first = UUID()
    let second = UUID()
    lifecycle.answer(first, ring: ring("!a"))
    lifecycle.answer(second, ring: ring("!b"))
    #expect(lifecycle.abandon(first)?.roomId == "!a")
    #expect(lifecycle.abandon(first) == nil)
    #expect(lifecycle.pendingId(roomId: "!b") == second)
    #expect(lifecycle.isPending(second))
  }
}
