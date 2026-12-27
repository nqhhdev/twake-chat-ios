import Foundation
import Testing

@testable import AppShared

private final class ManualClock: Clock, @unchecked Sendable {
  struct Instant: InstantProtocol {
    var offset: Duration
    func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
    func duration(to other: Instant) -> Duration { other.offset - offset }
    static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
  }

  private let lock = NSLock()
  private var time = Instant(offset: .zero)
  private var sleepers: [UUID: (Instant, CheckedContinuation<Void, any Error>)] = [:]
  private var watchers: [CheckedContinuation<Void, Never>] = []

  var now: Instant { lock.withLock { time } }
  var minimumResolution: Duration { .zero }

  func sleep(until deadline: Instant, tolerance: Duration?) async throws {
    let id = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, any Error>) in
        register(id, deadline, continuation)
      }
    } onCancel: {
      let sleeper = lock.withLock { sleepers.removeValue(forKey: id) }
      sleeper?.1.resume(throwing: CancellationError())
    }
  }

  private func register(
    _ id: UUID, _ deadline: Instant, _ continuation: CheckedContinuation<Void, any Error>
  ) {
    lock.lock()
    let waiting = watchers
    watchers = []
    if Task.isCancelled {
      continuation.resume(throwing: CancellationError())
    } else if deadline <= time {
      continuation.resume()
    } else {
      sleepers[id] = (deadline, continuation)
    }
    lock.unlock()
    for watcher in waiting { watcher.resume() }
  }

  func sleeperAt(_ offset: Duration) async {
    while !isSleeping(until: offset) {
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        lock.lock()
        let found = sleepers.values.contains { $0.0.offset == offset }
        if !found { watchers.append(continuation) }
        lock.unlock()
        if found { continuation.resume() }
      }
    }
  }

  private func isSleeping(until offset: Duration) -> Bool {
    lock.withLock { sleepers.values.contains { $0.0.offset == offset } }
  }

  func advance(by duration: Duration) {
    lock.lock()
    time = time.advanced(by: duration)
    let due = sleepers.filter { $0.value.0 <= time }
    for id in due.keys { sleepers[id] = nil }
    lock.unlock()
    for sleeper in due.values { sleeper.1.resume() }
  }
}

private final class Box<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Value

  init(_ value: Value) { stored = value }

  var value: Value {
    get { lock.withLock { stored } }
    set { lock.withLock { stored = newValue } }
  }
}

private struct Fixture {
  let clock = ManualClock()
  let store: WidgetSnapshotStore
  let list = Box<AccountList?>(
    AccountList(accounts: [AccountRecord(userId: "@alice:b", slot: .legacy)]))
  let appLock = Box<Bool?>(false)
  let reloads = Box<[Duration]>([])
  let previews = Box(false)
  let counts = Box<Int?>(nil)
  let writer: WidgetSnapshotWriter
  let directory: URL

  init() {
    directory = FileManager.default.temporaryDirectory.appending(
      path: "widget-283-\(UUID().uuidString)", directoryHint: .isDirectory)
    store = WidgetSnapshotStore(containerURL: directory)
    let (clock, list, appLock, reloads) = (clock, list, appLock, reloads)
    let (previews, counts) = (previews, counts)
    writer = WidgetSnapshotWriter(
      store: store,
      environment: WidgetEnvironment(
        accounts: { list.value }, appLockIsOn: { appLock.value },
        showsPreviews: { previews.value }, count: { _ in counts.value },
        reload: { reloads.value.append(clock.now.offset) }),
      clock: clock)
  }

  func update(total: Int, userId: String = "@alice:b") async {
    await writer.update(.legacy) {
      WidgetSnapshot.Account(
        slot: "legacy", userId: userId, unreadTotal: total,
        rooms: [
          WidgetSnapshot.Room(
            id: "!r:b", name: "Secret room", unread: total, preview: "Secret text")
        ])
    }
  }

  func written(_ total: Int) async {
    while self.total != total {
      await writer.refresh()
      await Task.yield()
    }
    await writer.refresh()
  }

  var total: Int? { store.load()?.accounts.first?.unreadTotal }

  func remove() { try? FileManager.default.removeItem(at: directory) }
}

struct WidgetSnapshotWriterTests {
  @Test func writesOnceAfterTheDebounceWithTheLatestContent() async {
    let fixture = Fixture()
    defer { fixture.remove() }
    await fixture.update(total: 1)
    await fixture.update(total: 2)
    await fixture.clock.sleeperAt(.seconds(2))
    #expect(fixture.total == nil)
    fixture.clock.advance(by: .seconds(2))
    await fixture.writer.flush()
    #expect(fixture.total == 2)
    #expect(fixture.reloads.value == [.seconds(2)])
  }

  @Test func reloadsAtMostOnceInFifteenSecondsAndKeepsTheLastChange() async {
    let fixture = Fixture()
    defer { fixture.remove() }
    for (total, time) in [(1, 2), (2, 4), (3, 6)] {
      await fixture.update(total: total)
      await fixture.clock.sleeperAt(.seconds(time))
      fixture.clock.advance(by: .seconds(2))
      await fixture.written(total)
      if total > 1 { await fixture.clock.sleeperAt(.seconds(17)) }
      #expect(fixture.total == total)
      #expect(fixture.reloads.value == [.seconds(2)])
    }
    fixture.clock.advance(by: .seconds(11))
    await fixture.writer.flush()
    #expect(fixture.reloads.value == [.seconds(2), .seconds(17)])
  }

  @Test func doesNotWriteOrReloadWhenNothingChanged() async {
    let fixture = Fixture()
    defer { fixture.remove() }
    await fixture.update(total: 1)
    await fixture.writer.flush()
    fixture.clock.advance(by: .seconds(60))
    await fixture.update(total: 1)
    await fixture.writer.flush()
    #expect(fixture.reloads.value.count == 1)
  }

  @Test func turningAppLockOnRewritesAndReloadsAtOnce() async throws {
    let fixture = Fixture()
    defer { fixture.remove() }
    await fixture.update(total: 1)
    await fixture.writer.flush()
    fixture.appLock.value = true
    await fixture.writer.privacyChanged()
    let text = String(decoding: try #require(fixture.store.data()), as: UTF8.self)
    #expect(!text.contains("Secret room") && !text.contains("alice"))
    #expect(fixture.total == 1)
    #expect(fixture.reloads.value.count == 2)
  }

  @Test func signingOutDeletesTheFileAtOnceAndALateUpdateDoesNotBringItBack() async {
    let fixture = Fixture()
    defer { fixture.remove() }
    await fixture.update(total: 1)
    await fixture.writer.flush()
    fixture.list.value = AccountList()
    await fixture.writer.remove(.legacy)
    #expect(fixture.store.data() == nil)
    #expect(fixture.reloads.value.count == 2)
    await fixture.update(total: 5)
    await fixture.writer.flush()
    #expect(fixture.store.data() == nil)
  }

  @Test func theTotalIsTheStoredBadgeCountAndTheStoreIsOnlyRead() async throws {
    let name = "widget-283-\(UUID().uuidString)"
    defer { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
    let badges = try #require(AccountBadges(suiteName: name))
    let fixture = Fixture()
    defer { fixture.remove() }
    badges.record(7, for: .legacy)
    fixture.counts.value = badges.recorded(for: .legacy)
    await fixture.update(total: 0)
    await fixture.writer.flush()
    #expect(fixture.total == 7)
    let content = try #require(
      WidgetContent(
        snapshot: fixture.store.load(), appLockIsOn: false, showsPreviews: false,
        count: { badges.recorded(for: $0) }))
    #expect(content.unreadTotal == badges.total(for: AccountList(), including: .legacy))
    #expect(badges.recorded(for: .legacy) == 7)
  }

  @Test func turningPreviewsOffRewritesTheFile() async throws {
    let fixture = Fixture()
    defer { fixture.remove() }
    fixture.previews.value = true
    await fixture.update(total: 1)
    await fixture.writer.flush()
    #expect(fixture.store.load()?.accounts.first?.rooms.first?.preview == "Secret text")
    fixture.previews.value = false
    fixture.writer.scrub()
    #expect(fixture.store.load()?.accounts.first?.rooms.first?.preview == nil)
    #expect(fixture.reloads.value.count == 2)
  }

  @Test func scrubbingRemovesNamesBeforeItReturns() async throws {
    let fixture = Fixture()
    defer { fixture.remove() }
    await fixture.update(total: 1)
    await fixture.writer.flush()
    fixture.writer.scrub(.legacy)
    var text = String(decoding: try #require(fixture.store.data()), as: UTF8.self)
    #expect(!text.contains("Secret"))
    fixture.clock.advance(by: .seconds(60))
    await fixture.update(total: 2)
    await fixture.writer.flush()
    fixture.appLock.value = true
    fixture.writer.scrub()
    text = String(decoding: try #require(fixture.store.data()), as: UTF8.self)
    #expect(!text.contains("Secret") && !text.contains("alice"))
    fixture.list.value = AccountList()
    fixture.writer.scrub(.legacy)
    #expect(fixture.store.data() == nil)
  }

  @Test func aWriteAfterScrubbingDoesNotBringTheCachedRoomsBack() async {
    let fixture = Fixture()
    defer { fixture.remove() }
    await fixture.update(total: 1)
    await fixture.writer.flush()
    fixture.writer.scrub(.legacy)
    fixture.counts.value = 4
    await fixture.writer.refresh()
    #expect(fixture.total == 4)
    #expect(fixture.store.load()?.accounts.first?.rooms == [])
  }

  @Test func contentAskedForBeforeAScrubIsDropped() async {
    let fixture = Fixture()
    defer { fixture.remove() }
    await fixture.update(total: 1)
    fixture.writer.scrub(.legacy)
    await fixture.writer.flush()
    #expect(fixture.store.data() == nil)
  }

  @Test func scrubbingWhileContentIsBeingBuiltDropsIt() async {
    let fixture = Fixture()
    defer { fixture.remove() }
    await fixture.update(total: 1)
    await fixture.writer.flush()
    let writer = fixture.writer
    await writer.update(.legacy) {
      writer.scrub(.legacy)
      return WidgetSnapshot.Account(
        slot: "legacy", userId: "@alice:b", unreadTotal: 2,
        rooms: [WidgetSnapshot.Room(id: "!r:b", name: "Secret room", unread: 2)])
    }
    await writer.flush()
    #expect(fixture.store.load()?.accounts.first?.rooms == [])
  }

  @Test func contentAskedForAfterAScrubIsWritten() async {
    let fixture = Fixture()
    defer { fixture.remove() }
    await fixture.update(total: 1)
    await fixture.writer.flush()
    fixture.writer.scrub(.legacy)
    fixture.clock.advance(by: .seconds(60))
    await fixture.update(total: 2)
    await fixture.writer.flush()
    #expect(fixture.store.load()?.accounts.first?.rooms.map(\.name) == ["Secret room"])
  }

  @Test func keepsTheFileWhileTheAccountListCannotBeRead() async {
    let fixture = Fixture()
    defer { fixture.remove() }
    await fixture.update(total: 1)
    await fixture.writer.flush()
    fixture.list.value = nil
    await fixture.writer.refresh()
    #expect(fixture.total == 1)
  }

  @Test func clearCacheRemovesTheRoomsOfTheAccount() async {
    let fixture = Fixture()
    defer { fixture.remove() }
    await fixture.update(total: 1)
    await fixture.writer.flush()
    await fixture.writer.remove(.legacy)
    #expect(fixture.store.load()?.accounts.first?.rooms == [])
    #expect(fixture.total == 1)
  }

  @Test func anotherUserInTheSameSlotDoesNotGetTheOldRooms() async {
    let fixture = Fixture()
    defer { fixture.remove() }
    await fixture.update(total: 1)
    await fixture.writer.flush()
    fixture.list.value = AccountList(
      accounts: [AccountRecord(userId: "@bob:b", slot: .legacy)])
    fixture.counts.value = 2
    await fixture.writer.refresh()
    #expect(fixture.store.load()?.accounts.first?.rooms == [])
    #expect(fixture.store.load()?.accounts.first?.userId == "@bob:b")
  }

  @Test func aCountThatIsNotKnownYetIsNotWrittenAsZero() async {
    let fixture = Fixture()
    defer { fixture.remove() }
    await fixture.writer.refresh()
    #expect(fixture.store.data() == nil)
    fixture.counts.value = 0
    await fixture.writer.refresh()
    #expect(fixture.total == 0)
  }

  @Test func theListTriesEveryLengthBeforeItShowsOneRoom() {
    #expect(WidgetContent.listLengths(upTo: 3) == [3, 2, 1])
    #expect(WidgetContent.listLengths(upTo: 2) == [2, 1])
  }

  @Test func aPushOfAGoneAccountLeavesTheCountOfTheOthers() throws {
    let name = "widget-283-\(UUID().uuidString)"
    defer { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
    let badges = try #require(AccountBadges(suiteName: name))
    let other = AccountSlot(id: "other")
    let list = AccountList(accounts: [AccountRecord(userId: "@bob:b", slot: other)])
    badges.record(3, for: other)
    badges.record(22, for: .legacy)
    #expect(badges.totalIfGone(.legacy, userId: "@alice:b", in: list) == 3)
    #expect(badges.recorded(for: .legacy) == nil)
    #expect(badges.totalIfGone(other, userId: "@bob:b", in: list) == nil)
    #expect(badges.totalIfGone(other, userId: "@old:b", in: list) == 3)
    #expect(badges.recorded(for: other) == 3)
    badges.record(22, for: .legacy)
    #expect(badges.totalIfGone(.legacy, userId: nil, in: AccountList()) == 0)
    #expect(badges.totalIfGone(.legacy, userId: nil, in: nil) == nil)
    badges.record(22, for: .legacy)
    let readLate = AccountList(accounts: [AccountRecord(userId: "@alice:b", slot: .legacy)])
    #expect(badges.totalIfGone(.legacy, userId: nil, in: readLate) == nil)
    #expect(badges.recorded(for: .legacy) == 22)
  }
}
