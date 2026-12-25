import SwiftUI
import UIKit

enum ChatShortcut: Hashable {
  case newChat, quickSwitcher, searchChats, searchMessages, previousChat, nextChat
  case list(Int)
  case settings, closeChat

  static let lists = (0..<9).map(ChatShortcut.list)
  static let all: [ChatShortcut] =
    [.newChat, .quickSwitcher, .searchChats, .searchMessages, .previousChat, .nextChat] + lists
    + [.settings, .closeChat]

  var key: KeyEquivalent {
    switch self {
    case .newChat: "n"
    case .quickSwitcher: "k"
    case .searchChats, .searchMessages: "f"
    case .previousChat: .upArrow
    case .nextChat: .downArrow
    case .list(let index): KeyEquivalent(Character("\(index + 1)"))
    case .settings: ","
    case .closeChat: "w"
    }
  }

  var modifiers: EventModifiers {
    switch self {
    case .searchMessages: [.command, .shift]
    case .previousChat, .nextChat: [.command, .option]
    default: .command
    }
  }
}

enum ChatShortcutAction: Equatable {
  case startNewChat
  case openQuickSwitcher
  case searchChats
  case searchOpenChat
  case openChat(String)
  case selectList(Int)
  case showSettings
  case closeChat
}

@MainActor
struct ChatShortcutContext {
  var isLocked = false
  var isCallFullScreen = false
  var isAnsweringPrompt = false
  var destination = ChatShell.Destination.chats
  var isTwoColumn = false
  var isRoomPushed = false
  var roomId: String?
  var canSearchRoom = false
  var chatIds: [String] = []
  var chatIdsAtOpen: [String] = []
  var listCount = 0

  private var isListShown: Bool { isTwoColumn || !isRoomPushed }

  private var openChatId: String? { isTwoColumn || isRoomPushed ? roomId : nil }

  private var shownRoomId: String? {
    ChatShell.openRoom(roomId, on: destination, isPushed: isRoomPushed, isTwoColumn: isTwoColumn)
  }

  func action(for shortcut: ChatShortcut) -> ChatShortcutAction? {
    guard !isLocked, !isCallFullScreen, !isAnsweringPrompt else { return nil }
    switch shortcut {
    case .newChat: return .startNewChat
    case .quickSwitcher: return .openQuickSwitcher
    case .searchChats: return isListShown ? .searchChats : nil
    case .searchMessages:
      if shownRoomId != nil, canSearchRoom { return .searchOpenChat }
      return isListShown ? .searchChats : nil
    case .previousChat: return step(-1)
    case .nextChat: return step(1)
    case .list(let index):
      return isListShown && index < listCount ? .selectList(index) : nil
    case .settings: return destination == .settings ? nil : .showSettings
    case .closeChat: return shownRoomId == nil ? nil : .closeChat
    }
  }

  private func step(_ step: Int) -> ChatShortcutAction? {
    Self.chat(from: openChatId, by: step, in: chatIds, before: chatIdsAtOpen)
      .map(ChatShortcutAction.openChat)
  }

  static func chat(
    from current: String?, by step: Int, in shown: [String], before previous: [String]
  ) -> String? {
    let edge = step > 0 ? shown.first : shown.last
    guard let current else { return edge }
    if let index = shown.firstIndex(of: current) {
      return shown.indices.contains(index + step) ? shown[index + step] : nil
    }
    guard let index = previous.firstIndex(of: current) else { return edge }
    let following =
      step > 0 ? Array(previous[(index + 1)...]) : previous[..<index].reversed()
    let stillShown = Set(shown)
    return following.first { stillShown.contains($0) }
  }
}

struct ChatShortcutItem: Identifiable {
  let shortcut: ChatShortcut
  let title: String
  let perform: @MainActor () -> Void

  var id: ChatShortcut { shortcut }
}

extension FocusedValues {
  @Entry var chatShortcuts: [ChatShortcutItem]?
}

private struct ChatShortcutButtons: View {
  let items: [ChatShortcutItem]
  let shortcuts: [ChatShortcut]

  var body: some View {
    ForEach(items.filter { shortcuts.contains($0.shortcut) }) { item in
      Button(item.title, action: item.perform)
        .keyboardShortcut(item.shortcut.key, modifiers: item.shortcut.modifiers)
    }
  }
}

struct ChatCommands: Commands {
  @FocusedValue(\.chatShortcuts) private var items

  var body: some Commands {
    CommandGroup(replacing: .newItem) { buttons([.newChat, .quickSwitcher]) }
    CommandGroup(replacing: .appSettings) { buttons([.settings]) }
    CommandGroup(replacing: .saveItem) { buttons([.closeChat]) }
    CommandMenu("Chats") {
      buttons([.searchChats, .searchMessages])
      Divider()
      buttons([.previousChat, .nextChat])
      Divider()
      buttons(ChatShortcut.lists)
    }
  }

  private func buttons(_ shortcuts: [ChatShortcut]) -> some View {
    ChatShortcutButtons(items: items ?? [], shortcuts: shortcuts)
  }
}

struct OffersChatShortcuts: ViewModifier {
  let items: [ChatShortcutItem]

  func body(content: Content) -> some View {
    if UIDevice.current.userInterfaceIdiom == .phone {
      content.background {
        ChatShortcutButtons(items: items, shortcuts: ChatShortcut.all)
          .opacity(0)
          .accessibilityHidden(true)
      }
    } else {
      content.focusedSceneValue(\.chatShortcuts, items)
    }
  }
}
