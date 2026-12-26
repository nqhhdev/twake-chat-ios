import AppShared
import Domain
import Foundation
import Testing

@testable import TwakeChat

private let accounts = AccountList(accounts: [
  AccountRecord(userId: "@alice:example.org", slot: .legacy)
])

private func query(appLockIsOn: Bool?) -> RoomEntityQuery {
  var query = RoomEntityQuery()
  query.directory = {
    RoomDirectory(
      snapshot: RoomIndexSnapshot(accounts: [
        RoomIndexSnapshot.Account(
          slot: "legacy", userId: "@alice:example.org",
          rooms: [
            RoomIndexSnapshot.Room(id: "!team:example.org", name: "Đội Équipe"),
            RoomIndexSnapshot.Room(id: "!family:example.org", name: "Family"),
          ])
      ]),
      appLockIsOn: appLockIsOn, accounts: accounts)
  }
  query.accountCount = { 1 }
  return query
}

struct ChatIntentsTests {
  @Test func theQueryIgnoresAccentsAndGivesAChatPerAccountAndRoom() async throws {
    let found = try await query(appLockIsOn: false).entities(matching: "doi equipe")

    #expect(found.map(\.name) == ["Đội Équipe"])
    #expect(found.map(\.account) == [nil])
    #expect(
      found.map(\.id) == [
        WidgetLink(userId: "@alice:example.org", roomId: "!team:example.org").url?.absoluteString
      ])
  }

  @Test func withAppLockOnTheQueryGivesNoNames() async throws {
    let locked = query(appLockIsOn: true)
    let saved = try #require(
      WidgetLink(userId: "@alice:example.org", roomId: "!team:example.org").url?.absoluteString)

    #expect(try await locked.suggestedEntities().isEmpty)
    #expect(try await locked.entities(matching: "").isEmpty)
    #expect(try await locked.entities(for: [saved]).map(\.name) == [nil])
    #expect(AccountEntityQuery.entities(accounts, appLockIsOn: true).map(\.name) == [nil])
  }

  @Test func onlyJoinedChatsAreIndexedAndAKnownPictureIsNotFetchedAgain() async {
    let picture = MediaReference(source: "mxc://example.org/a")
    let rooms = [
      RoomSummary(
        id: "!chat", name: "Chat", lastMessageText: "secret", lastMessageSender: "Bob",
        lastActivity: nil, avatar: picture),
      RoomSummary(
        id: "!invite", name: "Invite", lastMessageText: nil, lastMessageSender: nil,
        lastActivity: nil, isInvite: true),
    ]
    let writerKnows = [
      "!chat": RoomIndexSnapshot.Room(
        id: "!chat", name: "Chat", picture: Data([1]), pictureSource: picture.source)
    ]
    let index = RecordingIndex()
    let container = FileManager.default.temporaryDirectory.appending(
      path: "chat-intents-284-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: container) }
    let writer = RoomIndexWriter(
      store: RoomIndexStore(containerURL: container), index: index,
      environment: RoomIndexEnvironment(
        accounts: { accounts }, appLockIsOn: { false }, changed: {}),
      clock: ContinuousClock())

    await writer.update(.legacy) { _ in
      await IndexedRooms.update(
        rooms, known: writerKnows, isComplete: true, isGone: { _ in false }
      ) { _ in
        Issue.record("The picture is already known")
        return nil
      }
    }
    await writer.flush()

    #expect(await index.rooms.map(\.name) == ["Chat"])
    #expect(await index.rooms.map(\.picture) == [Data([1])])
  }

  @Test @MainActor func aLinkWithADraftReachesTheShell() {
    let router = LinkRouter(rooms: nil, openDirectChat: nil)

    router.open(roomId: "!team:example.org", draft: "Hello")

    #expect(
      router.opening
        == LinkRouter.Opening(roomId: "!team:example.org", eventId: nil, draft: "Hello"))
  }
}

private actor RecordingIndex: RoomSearchIndex {
  private(set) var rooms: [IndexedRoom] = []

  func index(_ rooms: [IndexedRoom]) { self.rooms += rooms }
  func remove(identifiers: [String]) {}
  func remove(domains: [String]) {}
  func removeAll() {}
}
