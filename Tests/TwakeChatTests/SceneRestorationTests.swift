import AppShared
import Domain
import Foundation
import Room
import SwiftUI
import Testing

@testable import TwakeChat

@MainActor
struct SceneRestorationTests {
  private static let slot = AccountSlot(id: "a")

  private static let stored = SavedPlace(
    slot: "a", tab: "chats", filter: "unread", roomId: "!a", threadRootId: "$root"
  ).encoded

  private static func summary(_ roomId: String, isInvite: Bool = false) -> RoomSummary {
    RoomSummary(
      id: roomId, name: "Room", lastMessageText: nil, lastMessageSender: nil, lastActivity: nil,
      isInvite: isInvite)
  }

  private func opened(
    _ restoration: SceneRestoration, isBlocked: Bool = false,
    found: RoomSummary? = SceneRestorationTests.summary("!a"), whileWaiting: () -> Void = {}
  ) async -> [String] {
    var opened: [String] = []
    await restoration.restore(
      isBlocked: { isBlocked },
      summary: { _ in
        whileWaiting()
        return found
      },
      open: { summary, threadId in opened += [summary.id, threadId ?? ""] })
    return opened
  }

  @Test func theStoredChatAndThreadOpenForTheSameAccount() async {
    let restoration = SceneRestoration()
    let place = restoration.begin(Self.stored, slot: Self.slot)
    #expect(place?.filter == "unread")
    #expect(restoration.isPending)
    #expect(await opened(restoration) == ["!a", "$root"])
    #expect(!restoration.isPending)
  }

  @Test func theAppsOwnPlaceWinsOverAnOlderSceneAndIsHeldUntilTheBackground() async {
    let restoration = SceneRestoration()
    let older = SavedPlace(slot: Self.slot.id, tab: "chats", filter: "all").encoded
    _ = restoration.begin(older, slot: Self.slot, takingOwn: { Self.stored })
    #expect(await opened(restoration) == ["!a", "$root"])
    #expect(restoration.isHoldingOwnPlace)
    restoration.appReachedBackground()
    #expect(!restoration.isHoldingOwnPlace)
  }

  @Test func theSceneStandsInWhenTheAppHasNoPlaceOfItsOwn() async {
    let restoration = SceneRestoration()
    _ = restoration.begin(Self.stored, slot: Self.slot, takingOwn: { nil })
    #expect(!restoration.isHoldingOwnPlace)
    #expect(await opened(restoration) == ["!a", "$root"])
  }

  @Test func aLaterScreenLeavesTheOwnPlaceWhereItIs() {
    let restoration = SceneRestoration()
    restoration.cancel()
    var isTaken = false
    _ = restoration.begin(
      Self.stored, slot: Self.slot,
      takingOwn: {
        isTaken = true
        return nil
      })
    #expect(!isTaken)
  }

  @Test func anotherAccountRestoresNothing() async {
    let restoration = SceneRestoration()
    #expect(restoration.begin(Self.stored, slot: AccountSlot(id: "b")) == nil)
    #expect(await opened(restoration).isEmpty)
  }

  @Test func aRoomThatWasLeftStaysOnTheList() async {
    let restoration = SceneRestoration()
    _ = restoration.begin(Self.stored, slot: Self.slot)
    #expect(await opened(restoration, found: nil).isEmpty)
    #expect(!restoration.isPending)
  }

  @Test func anInviteIsNotOpened() async {
    let restoration = SceneRestoration()
    _ = restoration.begin(Self.stored, slot: Self.slot)
    #expect(await opened(restoration, found: Self.summary("!a", isInvite: true)).isEmpty)
  }

  @Test func aPushOrLinkThatCameFirstWins() async {
    let restoration = SceneRestoration()
    restoration.cancel()
    #expect(restoration.begin(Self.stored, slot: Self.slot) == nil)
    #expect(await opened(restoration).isEmpty)
  }

  @Test func aPushThatArrivesWhileWaitingForTheRoomWins() async {
    let restoration = SceneRestoration()
    _ = restoration.begin(Self.stored, slot: Self.slot)
    #expect(await opened(restoration, whileWaiting: { restoration.cancel() }).isEmpty)
  }

  @Test func aShareSheetOrCallKeepsTheChatClosed() async {
    let restoration = SceneRestoration()
    _ = restoration.begin(Self.stored, slot: Self.slot)
    #expect(await opened(restoration, isBlocked: true).isEmpty)
    #expect(!restoration.isPending)
  }

  @Test func anAccountSwitchAfterTheFirstScreenRestoresNothing() async {
    let restoration = SceneRestoration()
    _ = restoration.begin(Self.stored, slot: Self.slot)
    #expect(restoration.begin(Self.stored, slot: Self.slot) == nil)
    #expect(await opened(restoration).isEmpty)
  }

  @Test func aRestoreCancelledByTheLockStaysForLater() async {
    let restoration = SceneRestoration()
    _ = restoration.begin(Self.stored, slot: Self.slot)
    let task = Task { @MainActor in await opened(restoration) }
    task.cancel()
    #expect(await task.value.isEmpty)
    #expect(restoration.isPending)
    #expect(await opened(restoration) == ["!a", "$root"])
  }

  @Test func nothingIsRestoredBeforeUnlockOrOffScreen() {
    #expect(!SceneRestoration.canRestore(isLocked: true, phase: .active))
    #expect(!SceneRestoration.canRestore(isLocked: false, phase: .background))
    #expect(SceneRestoration.canRestore(isLocked: false, phase: .active))
  }

  @Test(arguments: [
    SceneRestoration.Choice(tab: "settings", filter: "unread"),
    SceneRestoration.Choice(tab: "chats", filter: "all"),
    SceneRestoration.Choice(tab: "chats", filter: "unread", folderId: "work"),
    SceneRestoration.Choice(tab: "chats", filter: "unread", roomId: "!b"),
    SceneRestoration.Choice(tab: "chats", filter: "unread", isSearching: true),
  ])
  func whatThePersonChoosesWhileWaitingCancels(choice: SceneRestoration.Choice) async {
    let restoration = SceneRestoration()
    _ = restoration.begin(Self.stored, slot: Self.slot)
    #expect(await opened(restoration, whileWaiting: { restoration.personChose(choice) }).isEmpty)
    #expect(!restoration.isPending)
  }

  @Test func theRestoredTabAndFilterDoNotCancel() {
    let restoration = SceneRestoration()
    _ = restoration.begin(Self.stored, slot: Self.slot)
    restoration.personChose(SceneRestoration.Choice(tab: "chats", filter: "unread"))
    #expect(restoration.isPending)
  }

  @Test func unreadableStoredPlacesAreIgnored() {
    let restoration = SceneRestoration()
    #expect(restoration.begin("{broken", slot: Self.slot) == nil)
    #expect(!restoration.isPending)
  }

  @Test func theScrollPlaceComesBackFromTheStoreAndForgettingRemovesIt() throws {
    let store = try #require(ScrollPlaceStore(suiteName: "scroll-\(UUID().uuidString)"))
    let memory = TimelineScrollMemory.stored(in: store, for: Self.slot)
    memory.remember(.message(eventId: "$1"), ofRoom: "!a")
    memory.remember(.bottom, ofRoom: "!b")
    let relaunched = TimelineScrollMemory.stored(in: store, for: Self.slot)
    #expect(relaunched.position(ofRoom: "!a") == .message(eventId: "$1"))
    #expect(relaunched.position(ofRoom: "!b") == .bottom)
    relaunched.forget()
    relaunched.remember(.bottom, ofRoom: "!c")
    #expect(store.places(for: Self.slot).isEmpty)
    #expect(relaunched.position(ofRoom: "!a") == nil)
  }
}
