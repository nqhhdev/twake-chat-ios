import Foundation
import Testing

@testable import AppShared

private func room(
  _ id: String, activity: Double = 0, avatar: Data? = nil, preview: String? = nil
) -> WidgetSnapshot.Room {
  WidgetSnapshot.Room(
    id: id, name: "Room \(id)", unread: 2, activity: Date(timeIntervalSince1970: activity),
    avatar: avatar, preview: preview)
}

private func account(
  _ slot: String = "legacy", userId: String? = "@alice:example.org", total: Int = 4,
  rooms: [WidgetSnapshot.Room] = [], favourites: [WidgetSnapshot.Room] = []
) -> WidgetSnapshot.Account {
  WidgetSnapshot.Account(
    slot: slot, userId: userId, unreadTotal: total, rooms: rooms, favourites: favourites)
}

struct WidgetSnapshotTests {
  @Test func encodesAndDecodes() throws {
    let snapshot = WidgetSnapshot(accounts: [
      account(rooms: [room("!a:b", avatar: Data([1, 2, 3]), preview: "hi")])
    ])
    let data = try #require(snapshot.encoded())
    #expect(WidgetSnapshot.decoded(from: data) == snapshot)
  }

  @Test func staysUnderTheSizeCapWithFiveFullAccounts() throws {
    let avatar = Data(repeating: 7, count: WidgetSnapshot.maximumAvatarBytes)
    let long = String(repeating: "𝕏", count: 500)
    let rooms = (0..<20).map {
      WidgetSnapshot.Room(
        id: "!\($0):example.org", name: long, unread: 1, avatar: avatar, preview: long)
    }
    let snapshot = WidgetSnapshot(
      accounts: (0..<5).map { account("\($0)", rooms: rooms, favourites: rooms) })
    let data = try #require(snapshot.encoded())
    #expect(data.count <= WidgetSnapshot.maximumBytes)
    let decoded = try #require(WidgetSnapshot.decoded(from: data))
    #expect(decoded.accounts.map(\.unreadTotal) == [4, 4, 4, 4, 4])
    #expect(decoded.accounts[0].rooms.count == WidgetSnapshot.maximumRooms)
  }

  @Test func dropsAnAvatarThatIsNotTiny() {
    let big = Data(count: WidgetSnapshot.maximumAvatarBytes + 1)
    #expect(room("!a:b", avatar: big).avatar == nil)
  }

  @Test func refusesAnUnknownVersionAndADamagedFile() throws {
    var snapshot = WidgetSnapshot(accounts: [account()])
    snapshot.version = WidgetSnapshot.currentVersion + 1
    let newer = try #require(snapshot.encoded())
    #expect(WidgetSnapshot.decoded(from: newer) == nil)
    #expect(WidgetSnapshot.decoded(from: Data("{".utf8)) == nil)
    #expect(WidgetSnapshot.decoded(from: Data("{\"version\":1}".utf8)) == nil)
    #expect(
      WidgetContent(snapshot: nil, appLockIsOn: false, showsPreviews: true, count: { _ in 9 })
        == nil)
  }

  @Test(arguments: [true, nil] as [Bool?])
  func keepsOnlyCountsWithAppLockOnOrUnknown(appLock: Bool?) throws {
    let full = room("!a:b", avatar: Data([1]), preview: "secret")
    let snapshot = WidgetSnapshot(accounts: [account(rooms: [full], favourites: [full])])
      .applying(appLockIsOn: appLock, showsPreviews: true)
    #expect(snapshot.isLocked)
    #expect(snapshot.accounts == [account(userId: nil)])
    let text = String(decoding: try #require(snapshot.encoded()), as: UTF8.self)
    #expect(!text.contains("secret") && !text.contains("Room") && !text.contains("alice"))
  }

  @Test func dropsPreviewsUnlessTheUserTurnedThemOn() {
    let snapshot = WidgetSnapshot(accounts: [account(rooms: [room("!a:b", preview: "hi")])])
    let off = snapshot.applying(appLockIsOn: false, showsPreviews: false)
    let on = snapshot.applying(appLockIsOn: false, showsPreviews: true)
    #expect(off.accounts[0].rooms[0].preview == nil)
    #expect(on.accounts[0].rooms[0].preview == "hi")
  }

  @Test func contentMergesAccountsAndPrefersTheRecordedCount() throws {
    let snapshot = WidgetSnapshot(accounts: [
      account(total: 4, rooms: [room("!old:b", activity: 1), room("!new:b", activity: 9)]),
      account("two", userId: "@bob:b", total: 3, rooms: [room("!mid:b", activity: 5)]),
    ])
    let content = try #require(
      WidgetContent(
        snapshot: snapshot, appLockIsOn: false, showsPreviews: false,
        count: { $0.id == "two" ? 10 : nil }))
    #expect(content.unreadTotal == 14)
    #expect(content.unread.map(\.link.roomId) == ["!new:b", "!mid:b", "!old:b"])
    #expect(content.unread[1].link.userId == "@bob:b")
  }

  @Test func contentHidesRoomsWhenAppLockTurnedOnAfterTheWrite() throws {
    let snapshot = WidgetSnapshot(accounts: [account(rooms: [room("!a:b")])])
    let content = try #require(
      WidgetContent(
        snapshot: snapshot, appLockIsOn: true, showsPreviews: true, count: { _ in nil }))
    #expect(content.isLocked && content.unread.isEmpty && content.unreadTotal == 4)
  }

  @Test func linkEscapesTheAccountAndTheRoom() throws {
    let link = WidgetLink(userId: "@a/b?c#d:example.org", roomId: "!r%2F/x y:example.org")
    let url = try #require(link.url)
    #expect(url.scheme == "twakechat" && url.host() == "room")
    #expect(url.query() == nil && url.fragment() == nil)
    #expect(WidgetLink(url: url) == link)
  }

  @Test(arguments: [
    "https://room/%40a%3Ab/%21r%3Ab", "twakechat://user/%40a%3Ab/%21r%3Ab",
    "twakechat://room/%40a%3Ab", "twakechat://room/a/b", "twakechat://room/%40a/%21r/extra",
  ])
  func linkRefusesOtherURLs(text: String) throws {
    #expect(WidgetLink(url: try #require(URL(string: text))) == nil)
  }

  @Test func previewSettingIsOffByDefault() {
    let name = "widget-283-\(UUID().uuidString)"
    defer { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
    let setting = WidgetPreviewSetting(suiteName: name)
    #expect(!setting.isEnabled)
    setting.record(true)
    #expect(setting.isEnabled)
  }
}
