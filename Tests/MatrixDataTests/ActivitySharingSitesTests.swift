import AppShared
import Foundation
import Security
import Testing

@testable import MatrixData

struct ActivitySharingSitesTests {
  private func repository(sharing: Bool) throws -> MatrixAuthenticationRepository {
    let store = FileManager.default.temporaryDirectory.appending(path: "store-\(UUID())")
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    let repository = MatrixAuthenticationRepository.forTests(
      storeDirectory: store,
      sessionStore: KeychainSessionStore(
        service: "app.twake.ios.chat.tests.sharing", accessGroup: "tests",
        items: InMemoryKeychainItems(failing: errSecMissingEntitlement)))
    try JSONEncoder().encode(sharing).write(to: repository.activitySharing.file)
    return repository
  }

  private func receipt(sharing: Bool) -> SentReceipt {
    sharing ? .read : .readPrivate
  }

  @Test(arguments: [true, false])
  func markingAChatReadFromTheList(sharing: Bool) async throws {
    let room = FakeActivityRoom()
    let proxy = RoomListProxy(authentication: try repository(sharing: sharing))
    await proxy.substitute(room: room)

    try await proxy.setUnread(false, roomId: "!a:x")

    #expect(room.sent == [.read(receipt(sharing: sharing)), .unreadFlag(false)])
  }

  @Test(arguments: [true, false])
  func markingAsReadFromANotification(sharing: Bool) async throws {
    let room = FakeActivityRoom()
    let proxy = NotificationActionProxy(authentication: try repository(sharing: sharing))
    await proxy.substitute(room: room)

    try await proxy.markAsRead(roomId: "!a:x")

    #expect(room.sent == [.read(receipt(sharing: sharing)), .unreadFlag(false)])
  }

  @Test(arguments: [true, false])
  func replyingFromANotification(sharing: Bool) async throws {
    let room = FakeActivityRoom()
    let proxy = NotificationActionProxy(authentication: try repository(sharing: sharing))
    await proxy.substitute(room: room)

    try await proxy.reply(text: "Yes", roomId: "!a:x", threadId: nil, eventId: "$e")

    #expect(room.sent == [.message, .read(receipt(sharing: sharing)), .unreadFlag(false)])
  }

  @Test(arguments: [true, false])
  func readingAndTypingInATimeline(sharing: Bool) async throws {
    let room = FakeActivityRoom()
    let proxy = TimelineProxy(
      roomId: "!a:x", authentication: try repository(sharing: sharing))
    await proxy.substitute(room: room, timeline: room)

    await proxy.markAsRead()
    await proxy.setTyping(true)

    #expect(
      room.sent == [.read(receipt(sharing: sharing)), .read(.fullyRead), .typing(sharing)])
  }
}
