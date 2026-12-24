import DesignSystem
import Observation
import SwiftUI
import Testing
import UIKit

@MainActor
struct PreviewContextMenuListTests {
  @Observable
  final class Rows {
    var names = ["a", "b"]
    @ObservationIgnored var released: [String] = []
  }

  struct Screen: View {
    let rows: Rows

    var body: some View {
      List {
        ForEach(rows.names, id: \.self) { name in
          Button(name) {}
            .previewContextMenu(
              PreviewContextMenu(
                sections: { [] },
                preview: {
                  ContextMenuPreview(controller: UIViewController()) { rows.released.append(name) }
                },
                open: {}))
        }
      }
    }
  }

  private func coordinators(in view: UIView) -> [PreviewContextMenuCoordinator] {
    view.interactions.compactMap {
      ($0 as? UIContextMenuInteraction)?.delegate as? PreviewContextMenuCoordinator
    } + view.subviews.flatMap { coordinators(in: $0) }
  }

  private func settle(_ view: UIView, until condition: () -> Bool) async {
    for _ in 0..<10_000 where !condition() {
      view.setNeedsLayout()
      view.layoutIfNeeded()
      await Task.yield()
    }
  }

  @Test func aRowRemovedFromAListReleasesItsShownPreview() async throws {
    let rows = Rows()
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
    window.rootViewController = UIHostingController(rootView: Screen(rows: rows))
    window.isHidden = false
    defer { window.isHidden = true }
    await settle(window) { coordinators(in: window).count == 2 }
    let attached = coordinators(in: window)
    try #require(attached.count == 2)
    for coordinator in attached { _ = coordinator.showPreview() }

    rows.names = ["b"]
    await settle(window) { !rows.released.isEmpty }

    #expect(rows.released == ["a"])
  }
}
