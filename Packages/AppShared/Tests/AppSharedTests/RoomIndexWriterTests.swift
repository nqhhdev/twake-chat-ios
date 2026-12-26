import Foundation
import Testing

@testable import AppShared

private actor FakeIndex: RoomSearchIndex {
  private(set) var indexed: [String: IndexedRoom] = [:]
  private(set) var batches = 0

  func index(_ rooms: [IndexedRoom]) {
    batches += 1
    for room in rooms { indexed[room.identifier] = room }
  }

  func remove(identifiers: [String]) {
    for identifier in identifiers { indexed[identifier] = nil }
  }

  func remove(domains: [String]) {
    indexed = indexed.filter { !domains.contains($0.value.domain) }
  }

  func removeAll() {
    indexed = [:]
  }

  var names: [String] { indexed.values.map(\.name).sorted() }
}

private final class Settings: @unchecked Sendable {
  private let lock = NSLock()
  private var storedAccounts: AccountList
  private var storedLock: Bool? = false

  init(_ accounts: AccountList) {
    storedAccounts = accounts
  }

  var accounts: AccountList {
    get { lock.withLock { storedAccounts } }
    set { lock.withLock { storedAccounts = newValue } }
  }

  var appLockIsOn: Bool? {
    get { lock.withLock { storedLock } }
    set { lock.withLock { storedLock = newValue } }
  }
}

struct RoomIndexWriterTests {
  private let container = FileManager.default.temporaryDirectory.appending(
    path: "room-index-284-\(UUID().uuidString)", directoryHint: .isDirectory)
  private let index = FakeIndex()
  private let settings = Settings(
    AccountList(accounts: [AccountRecord(userId: "@alice:example.org", slot: .legacy)]))

  private var store: RoomIndexStore { RoomIndexStore(containerURL: container) }

  private func writer() -> RoomIndexWriter {
    let settings = settings
    return RoomIndexWriter(
      store: store, index: index,
      environment: RoomIndexEnvironment(
        accounts: { settings.accounts }, appLockIsOn: { settings.appLockIsOn }, changed: {}),
      clock: ContinuousClock())
  }

  private func show(
    _ names: [String], in writer: RoomIndexWriter, excluded: Set<String> = [],
    isComplete: Bool = true, gone: Set<String> = []
  ) async {
    await writer.update(.legacy) { _ in
      RoomIndexUpdate(
        rooms: names.map { RoomIndexSnapshot.Room(id: "!\($0)", name: $0) }, excluded: excluded,
        isComplete: isComplete, isGone: { gone.contains($0) })
    }
  }

  private var storedNames: [String] {
    (store.load()?.accounts.flatMap(\.rooms).map(\.name) ?? []).sorted()
  }

  @Test func addingRenamingAndLeavingAreFollowed() async {
    let writer = writer()
    await show(["Team", "Family"], in: writer)
    await writer.flush()
    #expect(await index.names == ["Family", "Team"])

    await writer.update(.legacy) { _ in
      RoomIndexUpdate(
        rooms: [RoomIndexSnapshot.Room(id: "!Team", name: "Crew")], isComplete: true)
    }
    await writer.flush()

    #expect(await index.names == ["Crew"])
    #expect(storedNames == ["Crew"])
  }

  @Test func changesInABurstAreIndexedOnce() async {
    let writer = writer()
    await show(["Team"], in: writer)
    await show(["Team", "Family"], in: writer)
    await writer.flush()

    #expect(await index.batches == 1)
    #expect(await index.names == ["Family", "Team"])
  }

  @Test func anUnchangedListIsNotIndexedAgain() async {
    let writer = writer()
    await show(["Team", "Family"], in: writer)
    await writer.flush()
    await show(["Family", "Team"], in: writer)
    await writer.flush()

    #expect(await index.batches == 1)
  }

  @Test func aPartialListKeepsOlderChatsButNotLeftOnes() async {
    let writer = writer()
    await show(["Team", "Old", "Left", "Archived"], in: writer)
    await writer.flush()

    let relaunched = self.writer()
    await show(
      ["Team"], in: relaunched, excluded: ["!Archived"], isComplete: false, gone: ["!Left"])
    await relaunched.flush()

    #expect(storedNames == ["Old", "Team"])
    #expect(await index.names == ["Old", "Team"])
  }

  @Test func leavingRemovesAtOnceAndAnOlderListDoesNotBringItBack() async {
    let writer = writer()
    await show(["Team", "Family"], in: writer)
    await writer.flush()

    await show(["Team", "Family", "New"], in: writer)
    await writer.removeRoom("!Family", in: .legacy)
    #expect(await index.names == ["Team"])
    #expect(storedNames == ["Team"])

    await writer.flush()
    #expect(await index.names == ["New", "Team"])
  }

  @Test func signOutAndClearCacheRemoveTheAccountAtOnceAndDropAWaitingList() async {
    let writer = writer()
    await show(["Team"], in: writer)
    await writer.flush()
    await show(["Team", "Family"], in: writer)

    await writer.remove(.legacy)
    #expect(await index.names.isEmpty)
    #expect(storedNames.isEmpty)

    await writer.flush()
    #expect(await index.names.isEmpty)
  }

  @Test(arguments: [true, nil])
  func turningAppLockOnEmptiesTheIndexAndNothingIsIndexedWhileItIsOn(appLockIsOn: Bool?)
    async
  {
    let writer = writer()
    await show(["Team"], in: writer)
    await writer.flush()

    settings.appLockIsOn = appLockIsOn
    await writer.privacyChanged()
    #expect(await index.names.isEmpty)
    #expect(store.load() == nil)

    await show(["Team", "Family"], in: writer)
    await writer.flush()
    #expect(await index.names.isEmpty)
    #expect(store.load() == nil)

    settings.appLockIsOn = false
    await writer.privacyChanged()
    await writer.flush()
    #expect(await index.names == ["Family", "Team"])
  }

  @Test func aLaunchThatCannotReadTheLockLeavesTheIndexAlone() async {
    let writer = writer()
    await show(["Team"], in: writer)
    await writer.flush()

    settings.appLockIsOn = nil
    await writer.refresh()

    #expect(await index.names == ["Team"])
  }

  @Test func refreshDropsAccountsThatAreNoLongerListed() async {
    let writer = writer()
    await show(["Team"], in: writer)
    await writer.flush()

    settings.accounts = AccountList()
    await writer.refresh()

    #expect(await index.names.isEmpty)
    #expect(storedNames.isEmpty)
  }
}
