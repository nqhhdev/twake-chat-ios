import DesignSystem
import Testing
import UIKit

@MainActor
struct PreviewContextMenuTests {
  @Test func theMenuKeepsSectionsOrderIconsStatesAndTheDestructiveStyle() throws {
    let coordinator = PreviewContextMenuCoordinator(
      menu: PreviewContextMenu(
        sections: {
          [
            [.button("Open", systemImage: "star") {}],
            [
              ContextMenuEntry(
                "Folders", systemImage: "folder",
                kind: .submenu([ContextMenuEntry("Work", kind: .toggle(isOn: true) {})]))
            ],
            [.button("Leave", systemImage: "trash", isDestructive: true) {}],
          ]
        },
        preview: { ContextMenuPreview(controller: UIViewController()) {} },
        open: {}))

    let sections = try coordinator.makeMenu().children.map { try #require($0 as? UIMenu) }

    #expect(sections.allSatisfy { $0.options.contains(.displayInline) })
    #expect(sections.map { $0.children.map(\.title) } == [["Open"], ["Folders"], ["Leave"]])
    let open = try #require(sections[0].children.first as? UIAction)
    #expect(open.image != nil)
    #expect(open.attributes == [])
    let folders = try #require(sections[1].children.first as? UIMenu)
    let work = try #require(folders.children.first as? UIAction)
    #expect(work.state == .on)
    let leave = try #require(sections[2].children.first as? UIAction)
    #expect(leave.attributes == .destructive)
  }
}
