import SwiftUI

@MainActor
public final class ContextMenuPreview {
  public let controller: UIViewController
  private var release: (@MainActor () -> Void)?

  public init(controller: UIViewController, release: @escaping @MainActor () -> Void) {
    self.controller = controller
    self.release = release
  }

  public func end() {
    release?()
    release = nil
  }
}

public struct PreviewContextMenu {
  let sections: @MainActor () -> [[ContextMenuEntry]]
  let preview: @MainActor () -> ContextMenuPreview
  let open: @MainActor () -> Void

  public init(
    sections: @escaping @MainActor () -> [[ContextMenuEntry]],
    preview: @escaping @MainActor () -> ContextMenuPreview,
    open: @escaping @MainActor () -> Void
  ) {
    self.sections = sections
    self.preview = preview
    self.open = open
  }
}

extension View {
  public func previewContextMenu(_ menu: PreviewContextMenu) -> some View {
    modifier(PreviewContextMenuModifier(menu: menu))
  }
}

private struct PreviewContextMenuModifier: ViewModifier {
  let menu: PreviewContextMenu
  @State private var row = PreviewContextMenuRow()

  func body(content: Content) -> some View {
    content
      .background(PreviewContextMenuAnchor(menu: menu, row: row).accessibilityHidden(true))
      .accessibilityActions {
        ForEach(ContextMenuEntry.spoken(menu.sections())) { entry in
          Button(entry.spokenTitle) { entry.perform() }
        }
      }
      .onDisappear { row.coordinator?.dismiss() }
  }
}

@MainActor
private final class PreviewContextMenuRow {
  weak var coordinator: PreviewContextMenuCoordinator?
}

private struct PreviewContextMenuAnchor: UIViewRepresentable {
  let menu: PreviewContextMenu
  let row: PreviewContextMenuRow

  func makeCoordinator() -> PreviewContextMenuCoordinator {
    PreviewContextMenuCoordinator(menu: menu)
  }

  func makeUIView(context: Context) -> PreviewContextMenuAnchorView {
    row.coordinator = context.coordinator
    return PreviewContextMenuAnchorView(coordinator: context.coordinator)
  }

  func updateUIView(_ view: PreviewContextMenuAnchorView, context: Context) {
    context.coordinator.menu = menu
    row.coordinator = context.coordinator
    view.attach()
  }

  static func dismantleUIView(
    _ view: PreviewContextMenuAnchorView, coordinator: PreviewContextMenuCoordinator
  ) {
    coordinator.detach()
  }
}

public final class PreviewContextMenuAnchorView: UIView {
  private let coordinator: PreviewContextMenuCoordinator

  public init(coordinator: PreviewContextMenuCoordinator) {
    self.coordinator = coordinator
    super.init(frame: .zero)
    isUserInteractionEnabled = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  public override func didMoveToWindow() {
    super.didMoveToWindow()
    attach()
  }

  public override func layoutSubviews() {
    super.layoutSubviews()
    attach()
  }

  func attach() {
    guard window != nil,
      let cell = sequence(first: superview, next: { $0?.superview })
        .lazy.compactMap({ $0 as? UICollectionViewCell }).first
    else { return }
    coordinator.attach(to: cell)
  }
}

@MainActor
public final class PreviewContextMenuCoordinator: NSObject, UIContextMenuInteractionDelegate {
  public var menu: PreviewContextMenu
  public private(set) lazy var interaction = UIContextMenuInteraction(delegate: self)
  private var shown: ContextMenuPreview?
  private var backgrounded: (any NSObjectProtocol)?

  public init(menu: PreviewContextMenu) {
    self.menu = menu
  }

  public func attach(to view: UIView) {
    guard interaction.view !== view, shown == nil else { return }
    interaction.view?.removeInteraction(interaction)
    view.addInteraction(interaction)
  }

  public func detach() {
    dismiss()
    interaction.view?.removeInteraction(interaction)
  }

  public func makeMenu() -> UIMenu {
    let sections = menu.sections().map { section in
      UIMenu(options: .displayInline, children: section.map(Self.element))
    }
    return UIMenu(children: sections)
  }

  private static func element(_ entry: ContextMenuEntry) -> UIMenuElement {
    let image = entry.systemImage.flatMap { UIImage(systemName: $0) }
    switch entry.kind {
    case .button(let isDestructive, let action):
      return UIAction(
        title: entry.title, image: image, attributes: isDestructive ? .destructive : []
      ) { _ in action() }
    case .toggle(let isOn, let action):
      return UIAction(title: entry.title, image: image, state: isOn ? .on : .off) { _ in action() }
    case .submenu(let entries):
      return UIMenu(title: entry.title, image: image, children: entries.map(element))
    }
  }

  public func showPreview() -> UIViewController {
    endPreview()
    let preview = menu.preview()
    shown = preview
    backgrounded = NotificationCenter.default.addObserver(
      forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.dismiss() }
    }
    return preview.controller
  }

  private func endPreview() {
    if let backgrounded { NotificationCenter.default.removeObserver(backgrounded) }
    backgrounded = nil
    shown?.end()
    shown = nil
  }

  func dismiss() {
    guard shown != nil else { return }
    interaction.dismissMenu()
    endPreview()
  }

  public func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
  ) -> UIContextMenuConfiguration? {
    UIContextMenuConfiguration(
      identifier: nil, previewProvider: { [weak self] in self?.showPreview() },
      actionProvider: { [weak self] _ in self?.makeMenu() })
  }

  public func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration,
    animator: any UIContextMenuInteractionCommitAnimating
  ) {
    let open = menu.open
    endPreview()
    animator.preferredCommitStyle = .dismiss
    animator.addCompletion { open() }
  }

  public func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    willEndFor configuration: UIContextMenuConfiguration,
    animator: (any UIContextMenuInteractionAnimating)?
  ) {
    endPreview()
  }
}
