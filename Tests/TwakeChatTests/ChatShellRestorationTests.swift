import AppShared
import Authentication
import AuthenticationTestSupport
import ChatList
import Domain
import DomainTestSupport
import Foundation
import Room
import SwiftUI
import Testing
import UIKit

@testable import TwakeChat

@MainActor
struct ChatShellRestorationTests {
  private struct SilentRoomList: RoomListRepository {
    func start() async throws(RoomListError) -> AsyncStream<[RoomSummary]> {
      AsyncStream { _ in }
    }
    func accept(roomId: String) async throws(RoomListError) {}
    func decline(roomId: String) async throws(RoomListError) {}
    func setUnread(_ unread: Bool, roomId: String) async throws(RoomListError) {}
    func setFavourite(_ favourite: Bool, roomId: String) async throws(RoomListError) {}
    func leave(roomId: String) async throws(RoomListError) {}
    func setMuted(_ muted: Bool, roomId: String) async throws(RoomListError) {}
    func stop() async {}
  }

  enum Arrival: CaseIterable {
    case push, draft, suggestedShare, link, filter, search
  }

  @Test(arguments: Arrival.allCases)
  func whatArrivesInTheShellEndsTheWaitingRestore(arrival: Arrival) async throws {
    let repository = FakeAuthenticationRepository()
    repository.restoreResult = .success(
      UserSession(
        userId: "@alice:example.org", deviceId: "DEVICE",
        homeserverURL: URL(string: "https://matrix.example.org")!, accessToken: "token",
        refreshToken: nil))
    let root = RootCoordinator(
      repository: repository, roomList: SilentRoomList(), defaultHomeserver: nil)
    await root.start()
    guard case .signedIn(let signedIn) = root.authentication?.screen else {
      Issue.record("expected the signed-in state")
      return
    }
    let chatList = try #require(root.chatList(for: signedIn))
    let restoration = SceneRestoration()
    _ = restoration.begin(
      SavedPlace(slot: "a", tab: "chats", filter: "all", roomId: "!a").encoded,
      slot: AccountSlot(id: "a"))
    let shell = ChatShell(
      chatList: chatList, signedIn: signedIn, settings: root.settings(for: signedIn),
      push: root.push, links: root.links, shares: root.shares,
      makePeopleSearch: root.peopleSearch(mode:onOpen:), makeRoom: root.room(for:onLeft:),
      isLocked: true)
    let scene = try #require(
      UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    defer { window.isHidden = true }
    var hasAppeared = false
    window.rootViewController = UIHostingController(
      rootView: shell.environment(CallCenter()).environment(restoration)
        .onAppear { hasAppeared = true })
    window.isHidden = false
    window.layoutIfNeeded()
    await waitUntil { hasAppeared }
    #expect(restoration.isPending)

    switch arrival {
    case .push: root.push.pendingRoomId = "!b"
    case .draft: root.push.pendingDraftUserId = "@bob:example.org"
    case .suggestedShare: root.shares.suggested = SharedItems(text: "Hi", roomId: "!b")
    case .link: root.links.opening = LinkRouter.Opening(roomId: "!b", eventId: nil)
    case .filter: chatList.filter = .unread
    case .search: chatList.query = "team"
    }

    await waitUntil { !restoration.isPending }
  }
}
