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
  let onForward: (TimelineMessage) -> Void
  /// Asks for a reason, then reports; for others' messages.
  var onReport: (TimelineMessage) -> Void = { _ in }
  /// Asks to confirm, then blocks the sender; for others' messages.
  var onBlock: (TimelineMessage) -> Void = { _ in }

  @State private var appeared = false
  @State private var isPickingReaction = false
  @State private var isSelectingText = false
  @State private var page = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @AccessibilityFocusState private var focusedKind: MessageActionKind?

  private static let tapbackHeight: CGFloat = 52
  private static let rowHeight: CGFloat = 44
  private static let gap: CGFloat = 8

  private var message: TimelineMessage { focus.message }
  private var side: HorizontalAlignment { message.isOwn ? .trailing : .leading }

  var body: some View {
    GeometryReader { proxy in
      let origin = proxy.frame(in: .global).origin
      let layout = layout(in: proxy.size.height, originY: origin.y)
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
            message: message, position: focus.position, isRead: focus.isRead,
            bubbleWidth: bubbleWidth, viewModel: viewModel, album: focus.album, isPreview: true
          )
          .frame(width: focus.frame.width, height: focus.frame.height, alignment: .top)
          // The lifted copy is only a picture of the message: links and media in it do not respond.
          .allowsHitTesting(false)
          .scaleEffect(layout.previewScale, anchor: message.isOwn ? .topTrailing : .topLeading)
          .frame(width: focus.frame.width, height: layout.previewHeight, alignment: .top)
          .scaleEffect(appeared ? 1.03 : 1, anchor: message.isOwn ? .trailing : .leading)
          .shadow(color: .black.opacity(appeared ? 0.18 : 0), radius: 12, y: 4)
          actionMenu(height: layout.menuHeight, scrolls: layout.scrollsMenu)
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
    .onExitCommand { retreat() }
    .accessibilityAction(.escape) { retreat() }
    .accessibilityAddTraits(.isModal)
  }

  // MARK: Layout

  private var selectableText: AttributedString? {
    MessageBody.selectableText(of: message.body, formatted: message.formatted)
  }

  private var pages: [[MessageActionKind]] {
    let transcribed: Bool
    if case .transcribed = viewModel.transcription(of: message) {
      transcribed = true
    } else {
      transcribed = false
    }
    let translated: Bool
    if case .translated = viewModel.translation(of: message) {
      translated = true
    } else {
      translated = false
    }
    let isText: Bool
    if case .text = message.body {
      isText = true
    } else {
      isText = false
    }
    return MessageActionPages.make(
      MessageActionContext(
        isSent: message.eventId != nil, isOwn: message.isOwn, isText: isText,
        hasText: RoomViewModel.text(of: message.body) != nil, hasSelectableText: selectableText != nil,
        hasMedia: message.media != nil,
        canSaveToPhotos: RoomViewModel.canSaveToPhotos(focus.album?.messages ?? [message]),
        canOpenThreads: viewModel.canOpenThreads, canSave: viewModel.canSave,
        isSaved: viewModel.isSaved(message), isPinned: viewModel.isPinned(message),
        canTranscribe: viewModel.canTranscribe(message), isTranscribed: transcribed,
        canTranslate: viewModel.canTranslate(message), isTranslated: translated,
        isEdited: message.isEdited, canEndPoll: viewModel.canEndPoll(message),
        canDelete: viewModel.canDelete(message)))
  }

  private var shown: [MessageActionKind] {
    guard !pages.isEmpty else { return [] }
    return pages[min(page, pages.count - 1)]
  }

  /// Where the layer's parts go on a screen `height` tall.
  struct Layout {
    let previewScale: CGFloat
    let previewHeight: CGFloat
    let menuHeight: CGFloat
    let scrollsMenu: Bool
    let top: CGFloat
  }

  /// The menu takes at most about half the screen and scrolls past that; the bubble shrinks to what is left; the stack
  /// starts where the tapback bar sits above the bubble, moved just enough to stay on screen, as iMessage moves a
  /// bubble near an edge.
  private func layout(in height: CGFloat, originY: CGFloat) -> Layout {
    Self.layout(
      rowTop: focus.frame.minY - originY, rowHeight: focus.frame.height, screenHeight: height,
      actionCount: shown.count)
  }

  /// The layout of a row at `rowTop` (in the layer's space) and `rowHeight` tall, with `actionCount` actions.
  static func layout(
    rowTop: CGFloat, rowHeight: CGFloat, screenHeight height: CGFloat, actionCount: Int
  ) -> Layout {
    let fullMenu = CGFloat(actionCount) * Self.rowHeight
    let menu = min(fullMenu, max(Self.rowHeight * 7, height * 0.45))
    let room = height - tapbackHeight - menu - 4 * gap
    let scale = min(1, max(0.3, room / max(rowHeight, 1)))
    let preview = rowHeight * scale
    let total = tapbackHeight + preview + menu + 2 * gap
    let natural = rowTop - tapbackHeight - gap
    return Layout(
      previewScale: scale, previewHeight: preview, menuHeight: menu, scrollsMenu: menu < fullMenu,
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

  /// The actions; when they do not all fit, the list scrolls inside its card.
  @ViewBuilder private func actionMenu(height: CGFloat, scrolls: Bool) -> some View {
    if scrolls {
      ScrollView { actionRows }
        .scrollIndicators(.visible)
        .frame(width: 240, height: height)
        .background(.regularMaterial, in: .rect(cornerRadius: 14))
        .clipShape(.rect(cornerRadius: 14))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
    } else {
      actionRows
        .frame(width: 240)
        .background(.regularMaterial, in: .rect(cornerRadius: 14))
        .clipShape(.rect(cornerRadius: 14))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
    }
  }

  private var actionRows: some View {
    VStack(spacing: 0) {
      ForEach(shown, id: \.self) { kind in
        if kind == .more { Divider().padding(.leading, 16) }
        Button {
          if kind == .more {
            advance()
          } else {
            if !kind.keepsLayerOpen { close() }
            perform(kind)
          }
        } label: {
          HStack(spacing: 12) {
            Image(systemName: icon(kind))
            Text(title(kind))
              .multilineTextAlignment(.leading)
            Spacer(minLength: 16)
          }
          .textStyle(TextStyles.bodyLarge)
          .foregroundStyle(kind.isDestructive ? SysColors.error : SysColors.onSurface)
          .padding(.horizontal, 16)
          .frame(minHeight: Self.rowHeight)
          .contentShape(Rectangle())
        }
        .buttonStyle(MenuRowButtonStyle())
        .accessibilityIdentifier(A11yIdentifiers.room.action(kind.rawValue))
        .accessibilityLabel(kind == .more ? moreLabel : title(kind))
        .accessibilityFocused($focusedKind, equals: kind)
      }
    }
    .id(page)
    .transition(reduceMotion ? .opacity : .push(from: .trailing))
    .animation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy, value: page)
  }

  private var moreLabel: String {
    localized("More actions, page \(page + 1) of \(pages.count)")
  }

  private func advance() {
    guard pages.count > 1 else { return }
    page = (page + 1) % pages.count
    focusedKind = shown.first
    AccessibilityNotification.LayoutChanged().post()
  }

  private func retreat() {
    if page > 0 {
      page -= 1
      focusedKind = shown.first
      AccessibilityNotification.LayoutChanged().post()
    } else {
      close()
    }
  }

  private func close() {
    withAnimation(.spring(response: 0.28, dampingFraction: 0.9)) { viewModel.focus = nil }
  }

  private func title(_ kind: MessageActionKind) -> String {
    switch kind {
    case .reply: localized("Reply")
    case .forward: localized("Forward")
    case .copy: localized("Copy")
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
    case .reply: "arrowshape.turn.up.left"
    case .forward: "arrowshape.turn.up.right"
    case .copy: "doc.on.doc"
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
    switch kind {
    case .reply: viewModel.reply(to: message)
    case .forward: onForward(message)
    case .copy: UIPasteboard.general.string = RoomViewModel.text(of: message.body)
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
    case .share: Task { await viewModel.share(focus.album?.messages ?? [message]) }
    case .saveToPhotos:
      Task { await viewModel.saveToPhotos(focus.album?.messages ?? [message]) }
    case .endPoll: Task { await viewModel.endPoll(message) }
    case .report: onReport(message)
    case .block: onBlock(message)
    case .delete: Task { await viewModel.delete(message) }
    case .more: break
    }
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

  init(message: TimelineMessage) { messages = [message] }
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
