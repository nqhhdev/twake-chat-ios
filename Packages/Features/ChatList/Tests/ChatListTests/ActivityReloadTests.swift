import Domain
import Foundation
import Testing

@testable import ChatList

@MainActor
struct ActivityReloadTests {
  private let a = ActivityHarness.room("!a:x")
  private let b = ActivityHarness.room("!b:x")

  private func harness() async -> ActivityHarness {
    let harness = ActivityHarness()
    harness.reactions.keys = ["!a:x": ["👍"], "!b:x": ["🎉"]]
    harness.threads.active = [
      "!a:x": [FakeActivityThreads.thread("!a:x", "$a")],
      "!b:x": [FakeActivityThreads.thread("!b:x", "$b")],
    ]
    await harness.start([a, b])
    return harness
  }

  private func keys(_ harness: ActivityHarness) -> [String] {
    harness.viewModel.reactions.map(\.key).sorted()
  }

  private func threadIds(_ harness: ActivityHarness) -> [String] {
    harness.viewModel.followedThreads.map(\.entry.threadId).sorted()
  }

  @Test func comingBackFromAChatDoesNotReloadAndPullToRefreshReloadsEverything() async {
    let harness = await harness()
    let visit = ActivityVisit()

    await harness.viewModel.activityAppeared(visit)
    await harness.send([a, ActivityHarness.room("!b:x", at: 9)])
    await harness.viewModel.activityAppeared(visit)

    #expect(harness.reactions.calls == [["!a:x", "!b:x"]])

    await harness.viewModel.refreshActivity()

    #expect(harness.reactions.calls.last == ["!a:x", "!b:x"])
    #expect(harness.threads.calls.count == 2)
    harness.stop()
  }

  @Test func openingAgainAsksOnlyForChangedRoomsAndReplacesOnlyTheirEntries() async {
    let harness = await harness()
    await harness.open()

    await harness.send([a, ActivityHarness.room("!b:x", at: 9)])
    #expect(harness.reactions.calls.count == 1)
    harness.reactions.keys = ["!b:x": ["🔥"]]
    harness.threads.active = [:]
    await harness.open()

    #expect(harness.reactions.calls.last == ["!b:x"])
    #expect(harness.threads.calls.last == ["!b:x"])
    #expect(keys(harness) == ["👍", "🔥"])
    #expect(threadIds(harness) == ["$a"])
    harness.stop()
  }

  @Test func theLastResultShowsBeforeTheReloadEnds() async {
    let harness = await harness()
    await harness.open()
    await harness.reactions.gate.close()

    let refresh = Task { await harness.viewModel.refreshActivity() }
    await harness.reactions.gate.waitForArrival()

    #expect(keys(harness) == ["🎉", "👍"])
    await harness.reactions.gate.open()
    _ = await refresh.value
    harness.stop()
  }

  @Test func aSecondOpenOfThirtyUnchangedRoomsOpensNoTimeline() async {
    let harness = ActivityHarness()
    await harness.start((0..<30).map { ActivityHarness.room("!\($0):x") })

    await harness.open()
    #expect(harness.reactions.openedTimelines == ActivityStore.reactionRoomLimit)
    #expect(harness.threads.calls.map(\.count) == [ActivityStore.threadRoomLimit])

    await harness.open()

    #expect(harness.reactions.openedTimelines == ActivityStore.reactionRoomLimit)
    #expect(harness.threads.calls.count == 1)
    harness.stop()
  }

  @Test func aLeftOrForgottenRoomLeavesNoEntry() async {
    let harness = await harness()
    harness.threads.followed = [FakeActivityThreads.thread("!b:x", "$chosen")]
    await harness.open()

    await harness.send([a])

    #expect(keys(harness) == ["👍"])
    #expect(threadIds(harness) == ["$a"])
    harness.stop()
  }

  @Test func aMutedRoomKeepsItsEntries() async {
    let harness = await harness()
    harness.threads.followed = [FakeActivityThreads.thread("!b:x", "$chosen")]
    await harness.open()

    await harness.send([a, ActivityHarness.room("!b:x", muted: true)])

    #expect(keys(harness) == ["🎉", "👍"])
    #expect(threadIds(harness) == ["$a", "$b", "$chosen"])

    await harness.viewModel.refreshActivity()

    #expect(harness.reactions.calls.last == ["!a:x", "!b:x"])
    #expect(threadIds(harness) == ["$a", "$b", "$chosen"])
    harness.stop()
  }

  @Test func aRoomReadTwoMinutesAgoIsReadAgainOnTheNextOpening() async {
    let harness = await harness()
    await harness.open()
    harness.reactions.keys["!a:x"] = ["👍", "🔥"]

    harness.clock.advance(by: .seconds(119))
    await harness.open()
    #expect(harness.reactions.calls.count == 1)

    harness.clock.advance(by: .seconds(1))
    await harness.open()

    #expect(harness.reactions.calls.last == ["!a:x", "!b:x"])
    #expect(keys(harness) == ["🎉", "👍", "🔥"])
    harness.stop()
  }

  @Test func comingBackReadsOnlyTheOpenedRoomAndOnlyWhenItIsOutdated() async {
    let harness = await harness()
    let visit = ActivityVisit()
    await harness.viewModel.activityAppeared(visit)

    visit.openedRooms = ["!b:x"]
    await harness.viewModel.activityAppeared(visit)
    #expect(harness.reactions.calls.count == 1)

    harness.clock.advance(by: .seconds(120))
    visit.openedRooms = ["!b:x"]
    await harness.viewModel.activityAppeared(visit)

    #expect(harness.reactions.calls.last == ["!b:x"])
    #expect(harness.reactions.calls.count == 2)
    #expect(harness.threads.calls.count == 1)
    harness.stop()
  }

  @Test func comingBackDropsAThreadUnfollowedInTheChatWithoutAskingAnyRoom() async {
    let harness = await harness()
    harness.threads.followed = [FakeActivityThreads.thread("!a:x", "$chosen")]
    let visit = ActivityVisit()
    await harness.viewModel.activityAppeared(visit)
    #expect(threadIds(harness) == ["$a", "$b", "$chosen"])

    harness.threads.followed = []
    harness.threads.prefs = [ThreadPrefEntry(roomId: "!a:x", threadId: "$a", pref: .unfollow)]
    await harness.viewModel.activityAppeared(visit)

    #expect(threadIds(harness) == ["$b"])
    #expect(harness.threads.calls.count == 1)
    #expect(harness.reactions.calls.count == 1)
    harness.stop()
  }

  @Test func aRoomEnteringTheRecentOnesWhileTheScreenIsOpenIsRead() async {
    let harness = ActivityHarness()
    let rooms = (0...ActivityStore.reactionRoomLimit).map { ActivityHarness.room("!\($0):x") }
    let last = rooms[ActivityStore.reactionRoomLimit]
    harness.reactions.keys = [last.id: ["👍"]]
    await harness.start(rooms)
    let visit = ActivityVisit()
    await harness.viewModel.activityAppeared(visit)
    #expect(harness.viewModel.reactions.isEmpty)

    await harness.send([last] + rooms.dropLast())
    await harness.viewModel.activityRoomsChanged(visit)

    #expect(harness.reactions.calls.last == [last.id])
    #expect(keys(harness) == ["👍"])
    harness.stop()
  }

  @Test func aRoomEnteringTheThreadRoomsWhileTheScreenIsOpenShowsItsThreads() async {
    let harness = ActivityHarness()
    let rooms = (0...ActivityStore.threadRoomLimit).map { ActivityHarness.room("!\($0):x") }
    let tenth = rooms[ActivityStore.threadRoomLimit - 1]
    let entering = rooms[ActivityStore.threadRoomLimit]
    harness.threads.active = [
      tenth.id: [FakeActivityThreads.thread(tenth.id, "$tenth")],
      entering.id: [FakeActivityThreads.thread(entering.id, "$entering")],
    ]
    await harness.start(rooms)
    let visit = ActivityVisit()
    await harness.viewModel.activityAppeared(visit)
    #expect(threadIds(harness) == ["$tenth"])
    let before = harness.viewModel.activityWindow

    await harness.send([entering] + rooms.dropLast())
    #expect(harness.viewModel.activityWindow != before)
    await harness.viewModel.activityRoomsChanged(visit)

    #expect(harness.threads.calls.count == 2)
    #expect(harness.threads.calls.last == [entering.id])
    #expect(threadIds(harness) == ["$entering"])
    #expect(harness.reactions.calls.count == 1)
    harness.stop()
  }

  @Test func aRemovedReactionOrRedactedMessageIsGoneOnceItsRoomIsReadAgain() async {
    let harness = await harness()
    await harness.open()

    harness.reactions.keys["!a:x"] = []
    await harness.viewModel.refreshActivity()

    #expect(keys(harness) == ["🎉"])
    harness.stop()
  }

  @Test func aThreadUnfollowedSinceIsNotListed() async {
    let harness = await harness()
    await harness.open()

    harness.threads.prefs = [ThreadPrefEntry(roomId: "!a:x", threadId: "$a", pref: .unfollow)]
    await harness.open()

    #expect(threadIds(harness) == ["$b"])
    harness.stop()
  }

  @Test func aFailedRoomKeepsItsEntriesAndIsAskedAgain() async {
    let harness = await harness()
    await harness.open()
    harness.reactions.failing = ["!a:x"]
    harness.threads.failing = ["!a:x"]
    harness.reactions.keys = [:]
    harness.threads.active = [:]

    await harness.viewModel.refreshActivity()

    #expect(keys(harness) == ["👍"])
    #expect(threadIds(harness) == ["$a"])

    harness.reactions.failing = []
    harness.threads.failing = []
    await harness.open()

    #expect(harness.reactions.calls.last == ["!a:x"])
    #expect(harness.threads.calls.last == ["!a:x"])
    #expect(keys(harness).isEmpty)
    harness.stop()
  }

  @Test func aCancelledLoadIsNotSavedAsNoActivity() async {
    let harness = await harness()
    let visit = ActivityVisit()
    await harness.reactions.gate.close()

    let load = Task { await harness.viewModel.activityAppeared(visit) }
    await harness.reactions.gate.waitForArrival()
    load.cancel()
    await harness.reactions.gate.open()
    await load.value

    #expect(harness.reactions.cancelledCalls == 1)
    #expect(!visit.isLoaded)

    await harness.viewModel.activityAppeared(visit)

    #expect(harness.reactions.calls.last == ["!a:x", "!b:x"])
    #expect(keys(harness) == ["🎉", "👍"])
    harness.stop()
  }

  @Test func leavingTheScreenCancelsAPullToRefresh() async {
    let harness = await harness()
    let visit = ActivityVisit()
    await harness.reactions.gate.close()

    let pull = Task {
      await visit.pull { _ = await harness.viewModel.refreshActivity() }
    }
    await harness.reactions.gate.waitForArrival()
    visit.leave()
    await harness.reactions.gate.open()
    await pull.value

    #expect(harness.reactions.cancelledCalls == 1)
    harness.stop()
  }

  @Test func aSecondLoadWaitsForTheFirstSoTheLimitsHold() async {
    let harness = await harness()
    await harness.reactions.gate.close()
    let first = Task { await harness.viewModel.refreshActivity() }
    await harness.reactions.gate.waitForArrival()

    let second = Task { await harness.viewModel.refreshActivity() }
    for _ in 0..<32 { await Task.yield() }

    #expect(harness.reactions.calls.count == 1)
    await harness.reactions.gate.open()
    _ = await (first.value, second.value)
    #expect(harness.reactions.calls.count == 2)
    harness.stop()
  }

  @Test func forgettingEmptiesTheActivityAlsoOfALoadStillRunning() async {
    let harness = await harness()
    harness.threads.followed = [FakeActivityThreads.thread("!a:x", "$chosen")]
    await harness.open()
    await harness.reactions.gate.close()
    let refresh = Task { await harness.viewModel.refreshActivity() }
    await harness.reactions.gate.waitForArrival()

    harness.viewModel.forgetActivity()
    await harness.reactions.gate.open()
    _ = await refresh.value

    #expect(harness.viewModel.reactions.isEmpty)
    #expect(harness.viewModel.followedThreads.isEmpty)
    harness.stop()
  }

  @Test func anotherAccountStartsWithNothing() async {
    let first = await harness()
    await first.open()
    let second = ActivityHarness()
    await second.start([a, b])

    #expect(second.viewModel.reactions.isEmpty)
    #expect(second.viewModel.followedThreads.isEmpty)
    first.stop()
    second.stop()
  }
}
