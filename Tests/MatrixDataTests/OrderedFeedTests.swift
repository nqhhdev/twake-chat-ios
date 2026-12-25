import Domain
import Foundation
import Testing

@testable import MatrixData

private let alice = "@alice:example.org"
private let me = "@me:example.org"
private let bob = "@bob:example.org"
private let room = "!room:example.org"

struct OrderedFeedTests {
  @Test func aLaterEmptyTypingListIsYieldedLast() async {
    let members = FakeMembers(holdingFirstLookupOf: [alice])
    let (typing, output) = AsyncStream<[String]>.makeStream()
    let feed = OrderedFeed.typing(excluding: me, names: members.names()) { output.yield($0) }
    let listener = TypingListener { feed.send($0) }
    var typed = typing.makeAsyncIterator()

    listener.call(typingUserIds: [alice, me])
    await members.waitForHeldLookup()
    listener.call(typingUserIds: [])
    members.release()

    #expect(await typed.next() == ["Alice"])
    #expect(await typed.next() == [])
  }

  @Test func aLookupThatNeverReturnsDoesNotHoldBackLaterLists() async {
    let members = FakeMembers(holdingFirstLookupOf: [alice])
    let (typing, output) = AsyncStream<[String]>.makeStream()
    let names = members.names { true }
    let feed = OrderedFeed.typing(excluding: me, names: names) { output.yield($0) }
    var typed = typing.makeAsyncIterator()

    feed.send([alice])
    #expect(await typed.next() == [alice])
    feed.send([])
    #expect(await typed.next() == [])
    await members.waitForHeldLookup()
    members.release()
  }

  @Test(.timeLimit(.minutes(1)))
  func hungNamesOfOneListShareOneTimeout() async {
    let members = FakeMembers(holdingFirstLookupOf: [alice, bob])
    let names = members.names { members.heldCount == 2 }
    let (typing, output) = AsyncStream<[String]>.makeStream()
    let feed = OrderedFeed.typing(excluding: me, names: names) { output.yield($0) }
    var typed = typing.makeAsyncIterator()

    feed.send([alice, bob])

    #expect(await typed.next() == [alice, bob])
    members.release()
  }

  @Test func namesKeepTheOrderOfTheList() async {
    let members = FakeMembers(holdingFirstLookupOf: [alice])
    let names = members.names()
    let looking = Task { await names.names(of: [alice, bob]) }

    await members.waitForHeldLookup()
    members.release()

    #expect(await looking.value == ["Alice", "Bob"])
  }

  @Test func noLookupStartsAfterStop() async {
    let members = FakeMembers()
    let names = members.names()

    let found = await Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return await names.names(of: [alice, bob])
    }.value

    #expect(found == [alice, bob])
    #expect(members.lookupCount == 0)
  }

  @Test func aQueuedTypingListDoesNotComeBackAfterTheRoomIsDropped() {
    var rows = TypingRows()
    rows.start(room)
    rows.apply(["Alice"], in: room)
    #expect(rows[room] == ["Alice"])

    rows.drop(room)
    rows.apply(["Alice"], in: room)
    #expect(rows[room] == [])

    rows.start(room)
    #expect(rows[room] == [])
  }

  @Test func aChangedDisplayNameShowsOnTheNextEvent() async {
    let members = FakeMembers()
    let (typing, output) = AsyncStream<[String]>.makeStream()
    let feed = OrderedFeed.typing(excluding: me, names: members.names()) { output.yield($0) }
    var typed = typing.makeAsyncIterator()

    feed.send([alice])
    #expect(await typed.next() == ["Alice"])
    members.rename(alice, to: "Alicia")
    feed.send([alice])
    #expect(await typed.next() == ["Alicia"])
  }

  @Test func nothingIsYieldedAfterStop() async {
    let members = FakeMembers(holdingFirstLookupOf: [alice])
    let (typing, output) = AsyncStream<[String]>.makeStream()
    let feed = OrderedFeed.typing(excluding: me, names: members.names()) { output.yield($0) }

    feed.send([alice])
    await members.waitForHeldLookup()
    feed.send([])
    feed.stop()
    await feed.finished()
    members.release()
    output.finish()

    var typed = typing.makeAsyncIterator()
    #expect(await typed.next() == nil)
  }

  @Test func anIdentityThatIsFineAgainLeavesNoWarning() async {
    let members = FakeMembers(holdingFirstLookupOf: [alice])
    let (warnings, output) = AsyncStream<[IdentityWarning]>.makeStream()
    let feed = OrderedFeed.identityWarnings(names: members.names()) { output.yield($0) }
    var warned = warnings.makeAsyncIterator()

    feed.send([IdentityChange(userId: alice, kind: .changed)])
    await members.waitForHeldLookup()
    feed.send([IdentityChange(userId: alice, kind: nil)])
    members.release()

    #expect(await warned.next() == [IdentityWarning(userId: alice, name: "Alice", kind: .changed)])
    #expect(await warned.next() == [])
  }

  @Test func aChatListRowKeepsTheLatestTypingList() async {
    let members = FakeMembers(holdingFirstLookupOf: [alice])
    let (events, output) = AsyncStream<RoomListEvent>.makeStream()
    let feed = OrderedFeed.typing(
      roomId: room, excluding: me, names: members.names(), events: output)
    let listener = TypingListener { feed.send($0) }
    var received = events.makeAsyncIterator()

    listener.call(typingUserIds: [alice])
    await members.waitForHeldLookup()
    listener.call(typingUserIds: [])
    members.release()

    for expected in [["Alice"], []] {
      guard case .typing(let roomId, let names) = await received.next() else {
        Issue.record("expected a typing event")
        return
      }
      #expect(roomId == room)
      #expect(names == expected)
    }
  }
}

private final class FakeMembers: @unchecked Sendable {
  private let lock = NSLock()
  private var displayNames = [alice: "Alice", bob: "Bob"]
  private var usersToHold: Set<String>
  private var held: [CheckedContinuation<Void, Never>] = []
  private var lookups = 0
  private let holds = AsyncStream<Void>.makeStream()

  init(holdingFirstLookupOf userIds: Set<String> = []) {
    usersToHold = userIds
  }

  var heldCount: Int { lock.withLock { held.count } }

  var lookupCount: Int { lock.withLock { lookups } }

  func names(expiring: @escaping @Sendable () -> Bool = { false }) -> MemberNames {
    MemberNames(clock: TimeoutClock(expired: expiring)) { await self.lookup($0) }
  }

  func rename(_ userId: String, to name: String) {
    lock.withLock { displayNames[userId] = name }
  }

  func waitForHeldLookup() async {
    var iterator = holds.stream.makeAsyncIterator()
    _ = await iterator.next()
  }

  func release() {
    let waiting = lock.withLock {
      defer { held = [] }
      return held
    }
    for continuation in waiting { continuation.resume() }
  }

  private func lookup(_ userId: String) async -> String? {
    let mustHold = lock.withLock {
      lookups += 1
      return usersToHold.remove(userId) != nil
    }
    if mustHold {
      await withCheckedContinuation { continuation in
        lock.withLock { held.append(continuation) }
        holds.continuation.yield()
      }
    }
    return lock.withLock { displayNames[userId] }
  }
}

private struct TimeoutClock: Clock {
  let expired: @Sendable () -> Bool

  var now: ContinuousClock.Instant { ContinuousClock().now }
  var minimumResolution: Duration { .zero }

  func sleep(until deadline: ContinuousClock.Instant, tolerance: Duration?) async throws {
    while !expired() {
      try Task.checkCancellation()
      await Task.yield()
    }
  }
}
