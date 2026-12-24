import SwiftUI

public struct ContextMenuEntry: Identifiable {
  public enum Kind {
    case button(isDestructive: Bool, action: @MainActor () -> Void)
    case toggle(isOn: Bool, action: @MainActor () -> Void)
    case submenu([ContextMenuEntry])
  }

  public let title: String
  public let systemImage: String?
  public let kind: Kind

  public let id: String
  public let spokenTitle: String
  public let isSwipeAction: Bool

  public init(
    _ title: String, id: String? = nil, spokenTitle: String? = nil, systemImage: String? = nil,
    isSwipeAction: Bool = false, kind: Kind
  ) {
    self.id = id ?? title
    self.spokenTitle = spokenTitle ?? title
    self.isSwipeAction = isSwipeAction
    self.title = title
    self.systemImage = systemImage
    self.kind = kind
  }

  @MainActor public func perform() {
    switch kind {
    case .button(_, let action), .toggle(_, let action): action()
    case .submenu: break
    }
  }

  public static func button(
    _ title: String, systemImage: String, isDestructive: Bool = false,
    isSwipeAction: Bool = false, action: @escaping @MainActor () -> Void
  ) -> ContextMenuEntry {
    ContextMenuEntry(
      title, systemImage: systemImage, isSwipeAction: isSwipeAction,
      kind: .button(isDestructive: isDestructive, action: action))
  }

  public static func spoken(_ sections: [[ContextMenuEntry]]) -> [ContextMenuEntry] {
    sections.flatMap { $0 }.flatMap(\.leaves).filter { !$0.isSwipeAction }
  }

  private var leaves: [ContextMenuEntry] {
    if case .submenu(let entries) = kind { return entries.flatMap(\.leaves) }
    return [self]
  }
}

public struct ContextMenuEntries: View {
  private let sections: [[ContextMenuEntry]]

  public init(_ sections: [[ContextMenuEntry]]) {
    self.sections = sections
  }

  public var body: some View {
    ForEach(Array(sections.enumerated()), id: \.offset) { index, section in
      if index > 0 { Divider() }
      ForEach(section) { entry in EntryView(entry: entry) }
    }
  }

  private struct EntryView: View {
    let entry: ContextMenuEntry

    var body: some View {
      switch entry.kind {
      case .button(let isDestructive, let action):
        Button(role: isDestructive ? .destructive : nil, action: action) { label }
      case .toggle(let isOn, let action):
        Toggle(entry.title, isOn: Binding(get: { isOn }, set: { _ in action() }))
      case .submenu(let entries):
        Menu {
          ForEach(entries) { child in AnyView(EntryView(entry: child)) }
        } label: {
          label
        }
      }
    }

    @ViewBuilder private var label: some View {
      if let systemImage = entry.systemImage {
        Label(entry.title, systemImage: systemImage)
      } else {
        Text(entry.title)
      }
    }
  }
}
