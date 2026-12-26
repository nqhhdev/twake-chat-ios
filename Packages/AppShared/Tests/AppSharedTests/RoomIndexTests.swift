import Foundation
import Testing

@testable import AppShared

struct RoomIndexTests {
  private let accounts = AccountList(
    accounts: [
      AccountRecord(userId: "@alice:example.org", slot: .legacy),
      AccountRecord(userId: "@bob:example.org", slot: AccountSlot(id: "two")),
    ], activeUserId: "@bob:example.org")

  private let snapshot = RoomIndexSnapshot(accounts: [
    RoomIndexSnapshot.Account(
      slot: "legacy", userId: "@alice:example.org",
      rooms: [
        RoomIndexSnapshot.Room(id: "!team:example.org", name: "Team"),
        RoomIndexSnapshot.Room(id: "!family:example.org", name: "Family"),
      ]),
    RoomIndexSnapshot.Account(
      slot: "two", userId: "@bob:example.org",
      rooms: [RoomIndexSnapshot.Room(id: "!work:example.org", name: "Team at work")]),
  ])

  private func directory(appLockIsOn: Bool? = false) -> RoomDirectory {
    RoomDirectory(snapshot: snapshot, appLockIsOn: appLockIsOn, accounts: accounts)
  }

  @Test func matchingListsTheActiveAccountFirstWithALinkPerRoom() {
    let found = directory().items(limit: 10) { $0.contains("Team") }

    #expect(found.map(\.name) == ["Team at work", "Team"])
    #expect(
      found.map(\.link) == [
        WidgetLink(userId: "@bob:example.org", roomId: "!work:example.org"),
        WidgetLink(userId: "@alice:example.org", roomId: "!team:example.org"),
      ])
    #expect(directory().items(limit: 1).count == 1)
  }

  @Test func identifiersResolveToTheirRoomOfTheirAccount() throws {
    let link = WidgetLink(userId: "@alice:example.org", roomId: "!team:example.org")
    let identifier = try #require(link.url?.absoluteString)
    let unknown = try #require(
      WidgetLink(userId: "@alice:example.org", roomId: "!gone:example.org").url?.absoluteString)

    #expect(directory().items(for: [identifier, unknown, "nonsense"]).map(\.name) == ["Team"])
  }

  @Test(arguments: [true, nil])
  func withAppLockOnNoNameIsReadButASavedChatStillOpens(appLockIsOn: Bool?) throws {
    let link = WidgetLink(userId: "@alice:example.org", roomId: "!team:example.org")
    let identifier = try #require(link.url?.absoluteString)
    let locked = directory(appLockIsOn: appLockIsOn)

    #expect(locked.items(limit: 10).isEmpty)
    #expect(
      locked.items(for: [identifier]) == [
        RoomDirectory.Item(link: link, name: nil, picture: nil)
      ])
  }

  @Test func roomsOfARemovedAccountAreNeverListed() throws {
    let remaining = AccountList(accounts: [
      AccountRecord(userId: "@bob:example.org", slot: AccountSlot(id: "two"))
    ])
    let directory = RoomDirectory(snapshot: snapshot, appLockIsOn: false, accounts: remaining)
    let identifier = try #require(
      WidgetLink(userId: "@alice:example.org", roomId: "!team:example.org").url?.absoluteString)

    #expect(directory.items(limit: 10).map(\.name) == ["Team at work"])
    #expect(directory.items(for: [identifier]).isEmpty)
  }

  @Test func theFileStaysUnderItsCapByDroppingPicturesBeforeRooms() throws {
    let rooms = (0..<200).map {
      RoomIndexSnapshot.Room(
        id: "!\($0):example.org", name: "Room \($0)", picture: Data(count: 4096),
        pictureSource: "mxc://example.org/\($0)")
    }
    let big = RoomIndexSnapshot(accounts: [
      RoomIndexSnapshot.Account(slot: "legacy", userId: "@alice:example.org", rooms: rooms)
    ])

    let fewerPictures = try #require(big.encoded(maximumBytes: 200_000))
    #expect(fewerPictures.data.count <= 200_000)
    #expect(fewerPictures.snapshot.accounts[0].rooms.count == 200)
    #expect(fewerPictures.snapshot.accounts[0].rooms[0].picture != nil)

    let fewerRooms = try #require(big.encoded(maximumBytes: 2000))
    #expect(fewerRooms.data.count <= 2000)
    #expect(fewerRooms.snapshot.accounts[0].rooms.first?.name == "Room 0")
  }
}
