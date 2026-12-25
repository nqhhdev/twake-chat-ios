import SwiftUI
import Testing

@testable import TwakeChat

@MainActor
struct ChatShortcutsTests {
  private func context(_ change: (inout ChatShortcutContext) -> Void = { _ in })
    -> ChatShortcutContext
  {
    var context = ChatShortcutContext(
      isTwoColumn: true, roomId: "b", canSearchRoom: true, chatIds: ["a", "b", "c"],
      listCount: 7)
    change(&context)
    return context
  }

  private func offered(_ context: ChatShortcutContext) -> [ChatShortcut] {
    ChatShortcut.all.filter { context.action(for: $0) != nil }
  }

  @Test func eachShortcutStartsItsAction() {
    let context = context()
    #expect(context.action(for: .newChat) == .startNewChat)
    #expect(context.action(for: .quickSwitcher) == .openQuickSwitcher)
    #expect(context.action(for: .searchChats) == .searchChats)
    #expect(context.action(for: .searchMessages) == .searchOpenChat)
    #expect(context.action(for: .previousChat) == .openChat("a"))
    #expect(context.action(for: .nextChat) == .openChat("c"))
    #expect(context.action(for: .list(0)) == .selectList(0))
    #expect(context.action(for: .list(6)) == .selectList(6))
    #expect(context.action(for: .list(7)) == nil)
    #expect(context.action(for: .settings) == .showSettings)
    #expect(context.action(for: .closeChat) == .closeChat)
  }

  @Test func nothingIsOfferedBehindTheLockACallOrAPrompt() {
    #expect(offered(context { $0.isLocked = true }).isEmpty)
    #expect(offered(context { $0.isCallFullScreen = true }).isEmpty)
    #expect(offered(context { $0.isAnsweringPrompt = true }).isEmpty)
  }

  @Test func aChatPushedOnAPhoneHidesWhatNeedsTheList() {
    let pushed = context {
      $0.isTwoColumn = false
      $0.isRoomPushed = true
    }
    #expect(pushed.action(for: .searchChats) == nil)
    #expect(pushed.action(for: .list(0)) == nil)
    #expect(pushed.action(for: .searchMessages) == .searchOpenChat)
    #expect(pushed.action(for: .nextChat) == .openChat("c"))
    #expect(pushed.action(for: .closeChat) == .closeChat)
  }

  @Test func withNoChatOpenThereIsNothingToCloseAndSearchGoesToTheList() {
    let list = context { $0.isTwoColumn = false }
    #expect(list.action(for: .closeChat) == nil)
    #expect(list.action(for: .searchMessages) == .searchChats)
    #expect(list.action(for: .nextChat) == .openChat("a"))
    #expect(list.action(for: .previousChat) == .openChat("c"))
  }

  @Test func anotherTabKeepsTheOpenChatAsTheStartingPoint() {
    let settings = context { $0.destination = .settings }
    #expect(settings.action(for: .settings) == nil)
    #expect(settings.action(for: .closeChat) == nil)
    #expect(settings.action(for: .searchMessages) == .searchChats)
    #expect(settings.action(for: .nextChat) == .openChat("c"))
  }

  @Test func theEndsOfTheListDoNotWrap() {
    #expect(context { $0.roomId = "a" }.action(for: .previousChat) == nil)
    #expect(context { $0.roomId = "c" }.action(for: .nextChat) == nil)
    #expect(context { $0.chatIds = [] }.action(for: .nextChat) == nil)
  }

  @Test(
    arguments: [
      (1, ["a", "c", "d"], "c"), (-1, ["a", "c", "d"], "a"), (1, ["a", "d"], "d"),
      (-1, ["c", "d"], nil), (1, ["a"], nil),
    ] as [(Int, [String], String?)])
  func aChatThatLeftTheListStepsFromWhereItWas(step: Int, shown: [String], expected: String?) {
    let found = ChatShortcutContext.chat(
      from: "b", by: step, in: shown, before: ["a", "b", "c", "d"])
    #expect(found == expected)
  }

  @Test func aChatNeverListedStartsAtAnEnd() {
    #expect(ChatShortcutContext.chat(from: "x", by: 1, in: ["a", "b"], before: []) == "a")
    #expect(ChatShortcutContext.chat(from: "x", by: -1, in: ["a", "b"], before: []) == "b")
  }

  @Test func theKeysDoNotRepeatOutsideTheSearchPair() {
    let keys = ChatShortcut.all.map { "\($0.key.character) \($0.modifiers.rawValue)" }
    #expect(Set(keys).count == keys.count)
  }
}
