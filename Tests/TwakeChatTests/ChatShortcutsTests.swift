import SwiftUI
import Testing
import UIKit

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
    #expect(offered(context { $0.isAppLocked = true }).isEmpty)
    #expect(offered(context { $0.isCallFullScreen = true }).isEmpty)
    #expect(offered(context { $0.openPrompts = [false, true] }).isEmpty)
    #expect(!offered(context { $0.openPrompts = [false, false] }).isEmpty)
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

  @Test func aPageOverTheListKeepsTheHiddenListStill() {
    let page = context { $0.isPageOverList = true }
    #expect(page.action(for: .previousChat) == nil)
    #expect(page.action(for: .nextChat) == nil)
    #expect(page.action(for: .list(0)) == nil)
    #expect(page.action(for: .searchChats) == nil)
    #expect(page.action(for: .searchMessages) == .searchOpenChat)
    #expect(page.action(for: .closeChat) == .closeChat)
  }

  @Test func theSystemKeepsItsOwnKeys() {
    let iPad = SystemKeys(hasMenuBar: true, opensWindows: true)
    #expect(ChatShortcut.newChat.modifiers(on: iPad) == [.command, .shift])
    #expect(ChatShortcut.closeChat.modifiers(on: iPad) == [.command, .shift])
    #expect(ChatShortcut.settings.modifiers(on: iPad) == [.command, .option])
    let phone = SystemKeys(hasMenuBar: false, opensWindows: false)
    #expect(ChatShortcut.newChat.modifiers(on: phone) == .command)
    #expect(ChatShortcut.closeChat.modifiers(on: phone) == .command)
    #expect(ChatShortcut.settings.modifiers(on: phone) == .command)
  }

  @Test(arguments: [false, true], [false, true])
  func theKeysDoNotRepeat(hasMenuBar: Bool, opensWindows: Bool) {
    let system = SystemKeys(hasMenuBar: hasMenuBar, opensWindows: opensWindows)
    let keys = ChatShortcut.all.map { "\($0.key.character) \($0.modifiers(on: system).rawValue)" }
    #expect(Set(keys).count == keys.count)
  }

  @Test(arguments: [UIModalPresentationStyle.pageSheet, .fullScreen])
  func onlyThePresentationInItsOwnWindowTurnsTheShortcutsOff(
    style: UIModalPresentationStyle
  ) throws {
    let scene = try #require(
      UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let own = UIWindow(windowScene: scene)
    let other = UIWindow(windowScene: scene)
    defer {
      own.isHidden = true
      other.isHidden = true
    }
    for window in [own, other] {
      window.rootViewController = UIViewController()
      window.isHidden = false
    }
    let anchor = UIView()
    own.rootViewController?.view.addSubview(anchor)
    let shell = ShellWindow()
    shell.anchor = anchor

    other.rootViewController?.present(UIViewController(), animated: false)
    #expect(!shell.isSomethingPresented)
    let cover = UIViewController()
    cover.modalPresentationStyle = style
    own.rootViewController?.present(cover, animated: false)
    #expect(shell.isSomethingPresented)
  }

  @Test func shortcutsWaitUntilTheShellIsInAWindow() throws {
    let scene = try #require(
      UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let shell = ShellWindow()
    #expect(shell.isSomethingPresented)
    let anchor = UIView()
    shell.anchor = anchor
    #expect(shell.isSomethingPresented)
    let window = UIWindow(windowScene: scene)
    defer { window.isHidden = true }
    window.rootViewController = UIViewController()
    window.isHidden = false
    window.rootViewController?.view.addSubview(anchor)
    #expect(!shell.isSomethingPresented)
  }
}
