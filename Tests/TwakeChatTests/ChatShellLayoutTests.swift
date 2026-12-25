import AppShared
import Testing

@testable import TwakeChat

/// The chat list sits beside the chat from 905 pt (ADR 0022); the tabs are the system tab view on every screen.
struct ChatShellLayoutTests {
  @Test func aPhoneHeldUprightHasOneColumn() {
    #expect(!ChatShell.Layout(width: 390).isTwoColumn)
  }

  @Test func aFoldedDuoHasOneColumn() {
    #expect(!ChatShell.Layout(width: 466).isTwoColumn)
  }

  @Test func anUnfoldedDuoHasTwoColumns() {
    #expect(ChatShell.Layout(width: 951).isTwoColumn)
  }

  @Test func anUnfoldedDuoHeldUprightHasOneColumn() {
    #expect(!ChatShell.Layout(width: 669).isTwoColumn)
  }

  @Test func aPhoneOnItsSideHasOneColumn() {
    #expect(!ChatShell.Layout(width: 844).isTwoColumn)
  }

  @Test func anIPadHasTwoColumns() {
    #expect(ChatShell.Layout(width: 1024).isTwoColumn)
  }

  @MainActor @Test func theRoomAndItsThreadKeepTheSameRoomOpen() {
    #expect(ChatShell.openRoom("!a", on: .chats, isPushed: true, isTwoColumn: false) == "!a")
    #expect(ChatShell.openRoom("!a", on: .chats, isPushed: false, isTwoColumn: true) == "!a")
  }

  @MainActor @Test func everyWayOutOfARoomClosesIt() {
    #expect(ChatShell.openRoom("!a", on: .chats, isPushed: false, isTwoColumn: false) == nil)
    #expect(ChatShell.openRoom("!a", on: .settings, isPushed: true, isTwoColumn: false) == nil)
    #expect(ChatShell.openRoom("!b", on: .chats, isPushed: true, isTwoColumn: false) == "!b")
    #expect(ChatShell.openRoom(nil, on: .chats, isPushed: true, isTwoColumn: true) == nil)
  }

  @MainActor @Test func onlyCriticalPressureReleasesARoomThatIsNotOnScreen() {
    func releases(
      _ level: MemoryPressureLevel, pushed: Bool = false, twoColumn: Bool = false,
      nothingUnsaved: Bool = true
    ) -> Bool {
      ChatShell.releasesRoom(
        on: level, isRoomPushed: pushed, isTwoColumn: twoColumn,
        holdsNothingUnsaved: nothingUnsaved)
    }
    #expect(releases(.critical))
    #expect(!releases(.warning))
    #expect(!releases(.critical, pushed: true))
    #expect(!releases(.critical, twoColumn: true))
    #expect(!releases(.critical, nothingUnsaved: false))
  }
}
