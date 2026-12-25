import DesignSystem
import Domain
import SwiftUI

/// The message a long press lifted, with where its row sits on screen, so the actions layer can draw it in place.
public struct MessageFocus: Equatable {
  let message: TimelineMessage
  let position: GroupPosition
  let isRead: Bool
  let album: AlbumRowModel?
  /// The row's frame in the global coordinate space.
  let frame: CGRect
}

/// Where a row last sat on screen. A plain box, not observed: scrolling updates it without redrawing the row.
final class FrameBox {
  var frame: CGRect = .zero
}

/// The long-press layer, as iMessage draws it: the chat blurs and dims, the pressed bubble lifts in place, the tapback
/// bar of quick reactions sits above it and the actions below it, both on the bubble's side. A tap outside closes it.
struct MessageActionsOverlay: View {
  let focus: MessageFocus
  let bubbleWidth: CGFloat
  let viewModel: RoomViewModel
  let onForward: ([TimelineMessage]) -> Void
  /// Asks for a reason, then reports; for others' messages.
  var onReport: (TimelineMessage) -> Void = { _ in }
  /// Asks to confirm, then blocks the sender; for others' messages.
  var onBlock: (TimelineMessage) -> Void = { _ in }

  @State private var appeared = false
  @State private var isPickingReaction = false
  @State private var isSelectingText = false
  @State private var pager = MessageActionPager()
  @State private var menuContentHeight: CGFloat = 0
  @State private var hasChangedPage = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @AccessibilityFocusState private var focusedAction: MessageActionKind?
  @ScaledMetric(relativeTo: .body) private var menuWidth: CGFloat = 240

  private static let tapbackHeight: CGFloat = 52
  private static let rowHeight: CGFloat = 44
  private static let gap: CGFloat = 8

  private var message: TimelineMessage { viewModel.presentMessage(focus.message) }
  private var media: [TimelineMessage] {
    viewModel.presentMedia(of: focus.message, album: focus.album)
  }
  private var pages: [[MessageActionKind]] {
    MessageActionPages.make(viewModel.menuContext(for: message, media: media))
  }
  private var shownActions: [MessageActionKind] {
    let pages = pages
    return pages.isEmpty ? [] : pages[pager.shown(of: pages.count)]
  }
  private var side: HorizontalAlignment { message.isOwn ? .trailing : .leading }

  var body: some View {
    GeometryReader { proxy in
      let origin = proxy.frame(in: .global).origin
      let layout = layout(in: proxy.size.height, originY: origin.y)
      let album = viewModel.presentAlbum(focus.album)
      ZStack(alignment: .topLeading) {
        Rectangle()
          .fill(.ultraThinMaterial)
          .overlay(Color.black.opacity(0.12))
          .ignoresSafeArea()
          .opacity(appeared ? 1 : 0)
          .onTapGesture { close() }
          .accessibilityLabel(localized("Close"))
          .accessibilityAddTraits(.isButton)
        VStack(alignment: side, spacing: Self.gap) {
          tapbackBar
            .padding(.leading, message.isOwn ? 0 : 40)
            .scaleEffect(
              appeared ? 1 : 0.4, anchor: message.isOwn ? .bottomTrailing : .bottomLeading
            )
            .opacity(appeared ? 1 : 0)
          // A tall message (an album, a long text) shrinks from its top corner to fit, as iMessage does, rather than
          // being cut; the row keeps its own height so nothing stretches.
          MessageRow(
            message: album?.messages.first ?? message, position: focus.position,
            isRead: focus.isRead, bubbleWidth: bubbleWidth, viewModel: viewModel, album: album,
            isPreview: true
          )
          .frame(width: focus.frame.width, height: focus.frame.height, alignment: .top)
          // The lifted copy is only a picture of the message: links and media in it do not respond.
          .allowsHitTesting(false)
          .scaleEffect(layout.previewScale, anchor: message.isOwn ? .topTrailing : .topLeading)
          .frame(width: focus.frame.width, height: layout.previewHeight, alignment: .top)
          .scaleEffect(appeared ? 1.03 : 1, anchor: message.isOwn ? .trailing : .leading)
          .shadow(color: .black.opacity(appeared ? 0.18 : 0), radius: 12, y: 4)
          actionMenu(
            height: layout.menuHeight,
            width: min(menuWidth, focus.frame.width - (message.isOwn ? 0 : 40))
          )
          .padding(.leading, message.isOwn ? 0 : 40)
          .scaleEffect(appeared ? 1 : 0.6, anchor: message.isOwn ? .topTrailing : .topLeading)
          .opacity(appeared ? 1 : 0)
        }
        .frame(width: focus.frame.width, alignment: message.isOwn ? .trailing : .leading)
        .offset(x: focus.frame.minX - origin.x, y: layout.top)
      }
    }
    .sheet(isPresented: $isPickingReaction) {
      MoreReactionsSheet { key in
        isPickingReaction = false
        Task { await viewModel.toggleReaction(key, on: message) }
        close()
      }
    }
    .sheet(isPresented: $isSelectingText, onDismiss: close) {
      if let text = selectableText { SelectTextSheet(text: text) }
    }
    .onAppear {
      withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) { appeared = true }
    }
    .background {
      Button(localized("Close")) { goBack() }
        .keyboardShortcut(.cancelAction)
        .opacity(0)
        .accessibilityHidden(true)
    }
    .accessibilityAction(.escape) { goBack() }
    .accessibilityAddTraits(.isModal)
  }

  // MARK: Layout

  private var selectableText: AttributedString? {
    MessageBody.selectableText(of: message.body, formatted: message.formatted)
  }

  struct Layout {
    let previewScale: CGFloat
    let previewHeight: CGFloat
    let menuHeight: CGFloat
    let scrollsMenu: Bool
    let top: CGFloat
  }

  private func layout(in height: CGFloat, originY: CGFloat) -> Layout {
    let estimate = CGFloat(shownActions.count) * Self.rowHeight
    return Self.layout(
      rowTop: focus.frame.minY - originY, rowHeight: focus.frame.height, screenHeight: height,
      menuContentHeight: menuContentHeight > 0 ? menuContentHeight : estimate)
  }

  static func layout(
    rowTop: CGFloat, rowHeight: CGFloat, screenHeight height: CGFloat, menuContentHeight: CGFloat
  ) -> Layout {
    let smallestPreview = min(rowHeight, max(rowHeight * 0.3, 80))
    let available = height - tapbackHeight - 4 * gap - smallestPreview
    let menu = min(menuContentHeight, max(Self.rowHeight * 3, available))
    let room = height - tapbackHeight - menu - 4 * gap
    let scale = min(1, max(0.3, room / max(rowHeight, 1)))
    let preview = rowHeight * scale
    let total = tapbackHeight + preview + menu + 2 * gap
    let natural = rowTop - tapbackHeight - gap
    return Layout(
      previewScale: scale, previewHeight: preview, menuHeight: menu,
      scrollsMenu: menu < menuContentHeight,
      top: max(gap, min(natural, height - total - gap)))
  }

  // MARK: Parts

  private var tapbackBar: some View {
    HStack(spacing: 2) {
      // Any other emoji, as iMessage's "+".
      let more = Button {
        isPickingReaction = true
      } label: {
        Image(systemName: "plus")
          .font(.system(size: 18, weight: .semibold))
          .foregroundStyle(SysColors.textSecondary)
          .frame(width: 42, height: 42)
          .background(SysColors.surface, in: Circle())
      }
      .buttonStyle(PressScaleButtonStyle())
      .accessibilityLabel(localized("More reactions"))
      ForEach(viewModel.reactionBar, id: \.self) { key in
        let isMine = message.reactions.contains { $0.key == key && $0.includesOwn }
        Button {
          Task { await viewModel.toggleReaction(key, on: message) }
          close()
        } label: {
          Text(key)
            .font(.system(size: 26))
            .frame(width: 42, height: 42)
            .background(SysColors.primary.opacity(isMine ? 0.18 : 0), in: Circle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(isMine ? localized("Remove \(key)") : localized("React \(key)"))
        .accessibilityIdentifier(A11yIdentifiers.room.reaction(key))
      }
      more
    }
    .padding(.horizontal, 6)
    .frame(height: Self.tapbackHeight)
    .background(.regularMaterial, in: Capsule())
    .overlay(Capsule().strokeBorder(.white.opacity(0.35), lineWidth: 0.5))
    .shadow(color: .black.opacity(0.15), radius: 10, y: 3)
    .disabled(message.eventId == nil)
  }

  private func actionMenu(height: CGFloat, width: CGFloat) -> some View {
    let pages = pages
    let page = pager.shown(of: pages.count)
    return ZStack(alignment: .top) {
      ScrollView {
        actionRows(pages: pages, page: page)
          .onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: {
            menuContentHeight = $0
          }
      }
      .scrollBounceBehavior(.basedOnSize)
      .id(page)
      .transition(reduceMotion ? .opacity : .push(from: .trailing))
    }
    .frame(width: width, height: height)
    .background(.regularMaterial, in: .rect(cornerRadius: 14))
    .clipShape(.rect(cornerRadius: 14))
    .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
  }

  private func actionRows(pages: [[MessageActionKind]], page: Int) -> some View {
    let kinds = pages.isEmpty ? [] : pages[page]
    return VStack(spacing: 0) {
      ForEach(kinds, id: \.self) { kind in
        if kind == .more { Divider().padding(.leading, 16) }
        actionRow(kind, page: page, count: pages.count)
          .onAppear {
            if hasChangedPage, kind == kinds.first { focusedAction = kind }
          }
      }
    }
  }

  private func actionRow(_ kind: MessageActionKind, page: Int, count: Int) -> some View {
    Button {
      if !kind.keepsLayerOpen { close() }
      perform(kind)
    } label: {
      HStack(spacing: 12) {
        Image(systemName: icon(kind))
          .frame(minWidth: 24)
        Text(title(kind))
          .multilineTextAlignment(.leading)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
      }
      .textStyle(TextStyles.bodyLarge)
      .foregroundStyle(kind.isDestructive ? SysColors.error : SysColors.onSurface)
      .padding(.horizontal, 16)
      .padding(.vertical, 8)
      .frame(minHeight: Self.rowHeight)
      .contentShape(Rectangle())
    }
    .buttonStyle(MenuRowButtonStyle())
    .accessibilityLabel(
      kind == .more ? localized("More actions, page \(page + 1) of \(count)") : title(kind)
    )
    .accessibilityIdentifier(A11yIdentifiers.room.action(kind.rawValue))
    .accessibilityFocused($focusedAction, equals: kind)
  }

  private func title(_ kind: MessageActionKind) -> String {
    switch kind {
    case .sendFailure:
      message.explainedFailure.map { viewModel.sendFailureReason($0, of: message) } ?? ""
    case .reply: localized("Reply")
    case .forward: localized("Forward")
    case .copy: localized("Copy")
    case .copyPicture: localized("Copy Picture")
    case .info: localized("Message Info")
    case .save: localized("Save")
    case .unsave: localized("Unsave")
    case .pin: localized("Pin")
    case .unpin: localized("Unpin")
    case .translate: localized("Translate")
    case .showOriginal: localized("Show Original")
    case .edit: localized("Edit")
    case .replyInThread: localized("Reply in Thread")
    case .selectText: localized("Select Text")
    case .select: localized("Select")
    case .copyLink: localized("Copy Link")
    case .seenBy: localized("Seen by")
    case .editHistory: localized("Edit History")
    case .transcribe: localized("Transcribe")
    case .hideTranscription: localized("Hide Transcription")
    case .share: localized("Share")
    case .saveToPhotos: localized("Save to Photos")
    case .endPoll: localized("End Poll")
    case .report: localized("Report")
    case .block: localized("Block")
    case .delete: localized("Delete")
    case .more: localized("More…")
    }
  }

  private func icon(_ kind: MessageActionKind) -> String {
    switch kind {
    case .sendFailure: "exclamationmark.circle"
    case .reply: "arrowshape.turn.up.left"
    case .forward: "arrowshape.turn.up.right"
    case .copy: "doc.on.doc"
    case .copyPicture: "photo.on.rectangle"
    case .info: "info.circle"
    case .save: "bookmark"
    case .unsave: "bookmark.slash"
    case .pin: "pin"
    case .unpin: "pin.slash"
    case .translate: "translate"
    case .showOriginal: "arrow.uturn.backward"
    case .edit: "pencil"
    case .replyInThread: "bubble.left.and.text.bubble.right"
    case .selectText: "selection.pin.in.out"
    case .select: "checkmark.circle"
    case .copyLink: "link"
    case .seenBy: "eye"
    case .editHistory: "clock.arrow.circlepath"
    case .transcribe: "text.quote"
    case .hideTranscription: "text.badge.minus"
    case .share: "square.and.arrow.up"
    case .saveToPhotos: "square.and.arrow.down"
    case .endPoll: "checkmark.circle"
    case .report: "exclamationmark.bubble"
    case .block: "hand.raised"
    case .delete: "trash"
    case .more: "ellipsis.circle"
    }
  }

  private func perform(_ kind: MessageActionKind) {
    let message = message
    let media = media
    switch kind {
    case .sendFailure: viewModel.showSendFailure(message)
    case .reply: viewModel.reply(to: message)
    case .forward: onForward(RoomViewModel.forwardable(media))
    case .copy: UIPasteboard.general.string = RoomViewModel.text(of: message.body)
    case .copyPicture: viewModel.startPictureCopy(media)
    case .info: viewModel.infoMessage = message
    case .save, .unsave: Task { await viewModel.toggleSaved(message) }
    case .pin, .unpin: Task { await viewModel.togglePin(message) }
    case .translate: viewModel.translate(message)
    case .showOriginal: viewModel.showOriginal(message)
    case .edit: viewModel.edit(message)
    case .replyInThread: viewModel.openThread(on: message)
    case .selectText: isSelectingText = true
    case .select: viewModel.startSelecting(message)
    case .copyLink: viewModel.copyLink(to: message)
    case .seenBy: viewModel.showReaders(of: message)
    case .editHistory: viewModel.historyMessage = message
    case .transcribe: Task { await viewModel.transcribe(message) }
    case .hideTranscription: viewModel.hideTranscription(of: message)
    case .share: Task { await viewModel.share(viewModel.shareable(media)) }
    case .saveToPhotos: Task { await viewModel.saveToPhotos(viewModel.shareable(media)) }
    case .endPoll: Task { await viewModel.endPoll(message) }
    case .report: onReport(message)
    case .block: onBlock(message)
    case .delete: Task { await viewModel.delete(message) }
    case .more: showNextPage()
    }
  }

  private func showNextPage() {
    let count = pages.count
    withAnimation(pageAnimation) { pager.advance(count: count) }
    announcePage(of: count)
  }

  private func goBack() {
    var earlier = pager
    guard earlier.back(count: pages.count) else { return close() }
    withAnimation(pageAnimation) { pager = earlier }
    announcePage(of: pages.count)
  }

  private var pageAnimation: Animation {
    reduceMotion ? .easeInOut(duration: 0.2) : .snappy
  }

  private func announcePage(of count: Int) {
    hasChangedPage = true
    let page = pager.shown(of: count)
    AccessibilityNotification.PageScrolled(localized("Page \(page + 1) of \(count)")).post()
  }

  private func close() {
    withAnimation(.spring(response: 0.28, dampingFraction: 0.9)) { viewModel.focus = nil }
  }
}

/// A menu row darkens while pressed, as iOS menus do.
struct MenuRowButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .background(Color.primary.opacity(configuration.isPressed ? 0.08 : 0))
  }
}

/// The message a sheet forwards; one sheet is one value.
struct ForwardItem: Identifiable {
  let messages: [TimelineMessage]
  let id = UUID()

  init(messages: [TimelineMessage]) { self.messages = messages }
}

/// Any emoji as a reaction, as iMessage's "+" offers: a grid of the common ones, grouped as the emoji keyboard is.
struct MoreReactionsSheet: View {
  let pick: (String) -> Void

  static let groups: [(String, [String])] = [
    (
      localized("Smileys"),
      [
        "😀", "😃", "😄", "😁", "😆", "🥹", "😅", "🤣", "🙂", "😉", "😊", "😇", "🥰", "😍", "🤩", "😘",
        "😋", "😜", "🤪", "🤔", "🤨", "😐", "🙄", "😏", "😮‍💨", "😌", "😴", "🤯", "🥳", "😎", "🤓", "😕",
        "🙁", "😳", "🥺", "😭", "😤", "😡", "🤬", "😱", "😨", "🤗", "🤭", "🫡", "🤫", "😶", "🫠", "🤐",
      ]
    ),
    (
      localized("Gestures"),
      ["👍", "👎", "👏", "🙌", "🫶", "🤝", "🙏", "✌️", "🤞", "🤟", "👌", "🤌", "👋", "💪", "👀", "🫡"]
    ),
    (
      localized("Hearts"),
      ["❤️", "🧡", "💛", "💚", "💙", "💜", "🖤", "🤍", "💔", "❤️‍🔥", "💯", "✨", "🔥", "⭐️", "🎉", "✅"]
    ),
  ]

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          ForEach(Self.groups, id: \.0) { group in
            Text(group.0).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 4)], spacing: 4) {
              ForEach(Array(group.1.enumerated()), id: \.offset) { _, key in
                Button {
                  pick(key)
                } label: {
                  Text(key).font(.system(size: 30)).frame(width: 44, height: 44)
                }
                .buttonStyle(PressScaleButtonStyle())
                .accessibilityLabel(localized("React \(key)"))
              }
            }
          }
        }
        .padding(16)
      }
      .navigationTitle(localized("Reactions"))
      .navigationBarTitleDisplayMode(.inline)
    }
    .presentationDetents([.medium, .large])
  }
}
