import DesignSystem
import Domain
import SwiftUI

/// What the timeline's scroll geometry reports, so one change handler can both follow the bottom and page at the top.
private struct TimelineScrollGeometry: Equatable {
  var isAtBottom: Bool
  var isNearTop: Bool
  var isNearBottom: Bool
  /// The loaded content is shorter than the viewport, so a few pages may load to fill it.
  var isShort: Bool
}

/// The scrolling timeline. New messages spring in from the bottom and the view follows them while the user is at the
/// bottom; scrolled up, a button brings the user back down, as in Telegram and iMessage.
struct TimelineScroll: View {
  private static let contentSpace = "timeline"

  let viewModel: RoomViewModel
  let bubbleWidth: CGFloat
  let columnWidth: CGFloat

  @State private var position = ScrollPosition(idType: String.self, edge: .bottom)
  @State private var isAtBottom = true
  @State private var isShort = false
  @State private var isNearTop = false
  @State private var isNearBottom = false
  @State private var pulls = 0
  /// The newest row when the user scrolled up; what arrives after it is counted on the scroll-down button.
  @State private var lastSeenRowId: String?
  @State private var shownLastRowId: String?
  @State private var visibleRows: VisibleRows
  @State private var isDividerAbove = false
  @State private var didInteract = false
  @State private var pendingScroll: PendingScroll?
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  init(
    viewModel: RoomViewModel, bubbleWidth: CGFloat, columnWidth: CGFloat,
    visibleRows: VisibleRows = VisibleRows()
  ) {
    self.viewModel = viewModel
    self.bubbleWidth = bubbleWidth
    self.columnWidth = columnWidth
    _visibleRows = State(initialValue: visibleRows)
  }

  private var followsBottom: Bool { isAtBottom && !viewModel.isFocused }

  private var topRequest: Int? {
    viewModel.readerTouched && isNearTop && !isShort && viewModel.isSceneActive ? pulls : nil
  }

  private var newerRequest: Int? {
    viewModel.isFocused && isNearBottom && viewModel.isSceneActive ? pulls : nil
  }

  private var needsOlder: Bool {
    guard case .loaded = viewModel.state else { return false }
    return switch viewModel.placeholder {
    case .loading: true
    case .paused: false
    case nil: isShort && !viewModel.reachedStart
    }
  }

  private var earlierMessagesRow: some View {
    let showsButton =
      viewModel.offersEarlierMessages && (viewModel.isHistoryPaused || !needsOlder)
    return ZStack {
      Button(localized("Load earlier messages")) {
        Task { await viewModel.resumeHistory() }
      }
      .buttonStyle(.bordered)
      .opacity(showsButton ? 1 : 0)
      .disabled(!showsButton)
      .accessibilityHidden(!showsButton)
      ProgressView()
        .opacity(viewModel.isLoadingOlder ? 1 : 0)
    }
    .padding()
  }

  var body: some View {
    let rows = viewModel.rows
    let newCount = max(
      ChatRow.incomingCount(after: lastSeenRowId, in: rows), viewModel.unreachedCount)
    let animatesAppend =
      !viewModel.isFocused
      && RoomMetrics.animatesAppend(previousLastId: shownLastRowId, rowIds: rows.map(\.id))
    ScrollView {
      LazyVStack(spacing: 0) {
        if let placeholder = viewModel.placeholder {
          // No message to show yet: say so in the middle of the screen instead of a small spinner at its top.
          TimelinePlaceholderView(placeholder: placeholder, bubbleWidth: bubbleWidth) {
            Task { await viewModel.resumeHistory() }
          }
        } else if !viewModel.reachedStart {
          earlierMessagesRow
        }
        if viewModel.reachedStart, !rows.contains(where: \.isMessage) {
          EmptyChatCardView(card: viewModel.emptyChatCard)
            .padding(.vertical, 24)
        }
        ForEach(rows) { row in
          ChatRowView(row: row, bubbleWidth: bubbleWidth, viewModel: viewModel)
            .frame(width: columnWidth, alignment: .leading)
            .modifier(
              TracksFrame(rowId: row.id, space: Self.contentSpace, visibleRows: visibleRows)
            )
            .transition(animatesAppend ? Self.insertion(for: row) : .identity)
        }
      }
      .padding(.horizontal, RoomMetrics.gutter)
      .padding(.vertical, 8)
      .animation(
        animatesAppend ? .spring(response: 0.38, dampingFraction: 0.78) : nil,
        value: rows.last?.id
      )
      .scrollTargetLayout()
      .frame(width: columnWidth + 2 * RoomMetrics.gutter, alignment: .leading)
      .coordinateSpace(.named(Self.contentSpace))
    }
    .scrollPosition($position, anchor: RoomMetrics.topAnchor)
    .onChange(of: rows.last?.id, initial: true) { _, lastId in shownLastRowId = lastId }
    .onChange(of: viewModel.scrollTarget, initial: true) { old, target in
      guard let target else { return }
      withAnimation(
        old == target || reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.85)
      ) {
        position.scrollTo(id: target, anchor: RoomMetrics.middleAnchor)
      }
      scrollAgain(to: target, anchorY: RoomMetrics.middleAnchor.y)
      viewModel.scrollTarget = nil
    }
    // Reopened where it was left (issue #138): the same message at the top, without animation. `initial` because the
    // target is set with the first messages, before this view shows.
    .onChange(of: viewModel.restoreTarget, initial: true) { _, target in
      guard let target else { return }
      var transaction = Transaction()
      transaction.disablesAnimations = true
      withTransaction(transaction) {
        position.scrollTo(id: target, anchor: RoomMetrics.topAnchor)
      }
      pendingScroll = PendingScroll(
        step: .restore(rowId: target, offset: viewModel.restoreOffset),
        actions: viewModel.readerActions)
      viewModel.restoreTarget = nil
    }
    .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.01) { ids in
      visibleRows.ids = Set(ids)
      if ids.contains(RoomViewModel.unreadDividerId) { viewModel.firstUnreadShown() }
      updateDividerPosition()
    }
    .onScrollPhaseChange { _, phase in
      if phase == .interacting {
        didInteract = true
        viewModel.readerMoved()
        if isNearTop || isNearBottom { pulls += 1 }
      } else if phase == .idle {
        if didInteract, isAtBottom { Task { await viewModel.readerSettledAtBottom() } }
        didInteract = false
        rememberPlace()
      }
    }
    .onChange(of: viewModel.unreadTarget, initial: true) { old, target in
      guard let target else { return }
      withAnimation(
        old == target || reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.85)
      ) {
        position.scrollTo(id: target, anchor: RoomMetrics.topAnchor)
      }
      scrollAgain(to: target, anchorY: RoomMetrics.topAnchor.y)
      viewModel.unreadTarget = nil
    }
    .onDisappear { rememberPlace() }
    .onChange(of: scenePhase) { _, phase in
      if phase == .background { rememberPlace() }
    }
    // Open on the newest message, and stay on it as messages arrive or pictures load.
    .defaultScrollAnchor(RoomMetrics.bottomAnchor)
    // Pinning size changes to the bottom while scrolled up would drag the reader with new
    // messages or with a prepend; only the bottom of a chat they are already following stays put.
    .defaultScrollAnchor(followsBottom ? RoomMetrics.bottomAnchor : nil, for: .sizeChanges)
    .scrollDismissesKeyboard(.interactively)
    .onScrollGeometryChange(for: TimelineScrollGeometry.self) { geometry in
      // The visible rect accounts for the insets (the composer, the safe area), unlike the bare content offset.
      TimelineScrollGeometry(
        isAtBottom: geometry.visibleRect.maxY >= geometry.contentSize.height - 80,
        isNearTop: geometry.contentOffset.y < 400,
        isNearBottom: geometry.visibleRect.maxY >= geometry.contentSize.height - 400,
        isShort: geometry.contentSize.height > 0
          && geometry.contentSize.height <= geometry.visibleRect.height + 8)
    } action: { _, geometry in
      lastSeenRowId = geometry.isAtBottom ? nil : viewModel.rows.last?.id
      withAnimation(.easeOut(duration: 0.2)) { isAtBottom = geometry.isAtBottom }
      viewModel.isFollowingLive = geometry.isAtBottom && !viewModel.isFocused
      isNearBottom = geometry.isNearBottom
      isShort = geometry.isShort
      isNearTop = geometry.isNearTop && !geometry.isShort
    }
    .onScrollGeometryChange(for: CGRect.self) { geometry in
      geometry.visibleRect
    } action: { _, visible in
      visibleRows.viewport = visible
    }
    .task(id: topRequest) {
      if topRequest != nil { await viewModel.loadOlderAtTop() }
    }
    .task(id: newerRequest) {
      if newerRequest != nil { await viewModel.loadNewerAtBottom() }
    }
    .task(id: needsOlder) {
      if needsOlder { await viewModel.loadOlderWhileVisible() }
    }
    .onChange(of: viewModel.rows.map(\.id)) { old, new in
      keepReadingPlace(from: old, to: new)
      updateDividerPosition()
    }
    // The SDK empties and refills a timeline after a gap in sync, and the keyboard resizes the view: either can leave
    // the scroll offset outside the new content, which shows as an empty screen until the user drags. Come back to
    // the newest message when nothing of the content is in view.
    .modifier(ReturnsToNewestWhenEmpty(position: $position))
    .modifier(
      RunsPendingScroll(pending: pendingScroll) { await run($0) }
    )
    // Sending brings the reader back to the newest message, as the Flutter chat does: the message they just wrote
    // shows even when they were reading older ones.
    .onChange(of: viewModel.sendCount) {
      withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
        position.scrollTo(edge: .bottom)
      }
    }
    // A list replaced as a whole while the user is on the newest message stays on the newest message.
    .onChange(of: rows.first?.id) {
      if isAtBottom, !viewModel.isFocused { position.scrollTo(edge: .bottom) }
    }
    .overlay(alignment: .top) {
      let shows = viewModel.showsUnreadPill(isDividerAbove: isDividerAbove)
      ZStack {
        if shows {
          UnreadPill(title: viewModel.unreadPillTitle, isLoading: viewModel.isFindingUnread) {
            Task { await viewModel.showFirstUnread() }
          }
          .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
        }
      }
      .animation(.easeOut(duration: 0.2), value: shows)
    }
    .overlay(alignment: .center) {
      if viewModel.isOpeningPlace, !viewModel.isFindingUnread {
        ProgressView()
          .padding(16)
          .background(.regularMaterial, in: .rect(cornerRadius: 12))
          .accessibilityLabel(localized("Loading"))
          .allowsHitTesting(false)
      }
    }
    .overlay(alignment: .bottom) {
      if viewModel.isFocused {
        Button {
          Task {
            await viewModel.returnToLive()
            viewModel.reachedLatest()
          }
        } label: {
          Label(localized("Jump to latest"), systemImage: "arrow.down.to.line")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(SysColors.primary)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .background(SysColors.onPrimary, in: Capsule())
            .shadow(color: .black.opacity(0.16), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .padding(.bottom, 12)
      }
    }
    .overlay(alignment: .bottomTrailing) {
      if !isAtBottom, !viewModel.isFocused {
        Button {
          viewModel.readerChose()
          viewModel.reachedLatest()
          withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            position.scrollTo(edge: .bottom)
          }
        } label: {
          Image(systemName: "chevron.down")
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(SysColors.primary)
            .frame(width: 40, height: 40)
            .background(SysColors.onPrimary, in: Circle())
            .shadow(color: .black.opacity(0.16), radius: 6, y: 2)
            .overlay(alignment: .top) {
              if newCount > 0 {
                Text(verbatim: newCount > 99 ? "99+" : "\(newCount)")
                  .textStyle(TextStyles.labelSmall)
                  .foregroundStyle(SysColors.onPrimary)
                  .padding(.horizontal, 6)
                  .frame(minWidth: 20, minHeight: 20)
                  .background(SysColors.primary, in: Capsule())
                  .offset(y: -10)
                  .contentTransition(.numericText())
                  .transition(.scale.combined(with: .opacity))
              }
            }
            .animation(.spring(response: 0.3, dampingFraction: 0.8), value: newCount)
        }
        .accessibilityLabel(
          newCount > 0
            ? localized("Scroll to the latest message, \(newCount) new")
            : localized("Scroll to the latest message")
        )
        .padding(16)
        .transition(.scale(scale: 0.6).combined(with: .opacity))
      }
    }
  }

  private func scrollAgain(to rowId: String, anchorY: CGFloat) {
    pendingScroll = MissedScroll.arming(rowId: rowId, anchorY: anchorY, isDragging: didInteract)
      .map { PendingScroll(step: .missed($0), actions: viewModel.readerActions) }
  }

  private func run(_ waiting: PendingScroll) async {
    switch waiting.step {
    case .missed(let missed):
      try? await Task.sleep(for: PendingScroll.settle)
      guard !Task.isCancelled, waiting.isCurrent(viewModel.readerActions) else { return }
      if missed.fires(shown: visibleRows.ids) {
        scroll(to: missed.rowId, anchorY: missed.anchorY)
      }
    case .restore(let target, let offset):
      await settle(waiting, on: target, offset: offset)
    }
    if !Task.isCancelled { pendingScroll = nil }
  }

  private func settle(_ waiting: PendingScroll, on target: String, offset: Double) async {
    var restore = RestoreScroll()
    while true {
      try? await Task.sleep(for: RestoreScroll.interval)
      guard !Task.isCancelled, waiting.isCurrent(viewModel.readerActions) else { return }
      let frame = visibleRows.ids.contains(target) ? visibleRows.frames[target] : nil
      switch restore.next(isShown: frame != nil, isDragging: didInteract) {
      case .wait:
        continue
      case .scrollAgain:
        scroll(to: target, anchorY: RoomMetrics.topAnchor.y)
      case .place:
        if offset != 0, let frame {
          scroll(
            to: target,
            anchorY: VisibleRows.restoreAnchorY(
              distance: offset, rowHeight: frame.height,
              viewportHeight: visibleRows.viewport.height))
        }
        return viewModel.restoreSettled(isAtBottom: isAtBottom)
      case .giveUp:
        if visibleRows.ids.isEmpty { position.scrollTo(edge: .bottom) }
        return viewModel.restoreMissed()
      case .abandon:
        return viewModel.restoreSettled(isAtBottom: isAtBottom)
      }
    }
  }

  private func rememberPlace() {
    let place = visibleRows.placeToSave(messages: messageRowIds)
    viewModel.rememberScroll(
      isAtBottom: isAtBottom, topRowId: place?.rowId, offset: place?.offset ?? 0)
  }

  private var messageRowIds: [String] { viewModel.rows.filter(\.isMessage).map(\.id) }

  private func updateDividerPosition() {
    let rows = viewModel.rows
    let above: Bool
    if let divider = rows.firstIndex(where: { $0.id == RoomViewModel.unreadDividerId }),
      let top = rows.firstIndex(where: { visibleRows.ids.contains($0.id) })
    {
      above = divider < top
    } else {
      above = false
    }
    if above != isDividerAbove { isDividerAbove = above }
  }

  /// Whether the viewport lies wholly above or below the content, so no row is in view.
  static func showsNothing(visible: CGRect, contentHeight: CGFloat) -> Bool {
    contentHeight > 0 && (visible.minY >= contentHeight || visible.maxY <= 0)
  }

  static func awaitsReturnToNewest(showsNothing: Bool, phase: ScrollPhase) -> Bool {
    showsNothing && phase == .idle
  }

  private func keepReadingPlace(from old: [String], to new: [String]) {
    guard !followsBottom,
      let place = visibleRows.readingPlace(messages: messageRowIds, old: old, new: new)
    else { return }
    scroll(to: place.rowId, anchorY: place.anchorY)
  }

  private func scroll(to rowId: String, anchorY: CGFloat) {
    let anchor = UnitPoint(x: 0, y: anchorY)
    var transaction = Transaction()
    transaction.disablesAnimations = true
    transaction.scrollTargetAnchor = anchor
    withTransaction(transaction) { position.scrollTo(id: rowId, anchor: anchor) }
  }

  /// A new bubble grows from its sender's side and rises a little; other rows fade in.
  private static func insertion(for row: ChatRow) -> AnyTransition {
    let isOwn: Bool? =
      switch row {
      case .message(let model): model.message.isOwn
      case .album(let model): model.messages.first?.isOwn
      case .other, .notices: nil
      }
    guard let isOwn else { return .opacity }
    return .asymmetric(
      insertion: .scale(scale: 0.85, anchor: isOwn ? .bottomTrailing : .bottomLeading)
        .combined(with: .offset(y: 12)).combined(with: .opacity),
      removal: .opacity.combined(with: .scale(scale: 0.9)))
  }
}

private struct ReturnsToNewestWhenEmpty: ViewModifier {
  private static let restBeforeReturn = Duration.milliseconds(500)

  @Binding var position: ScrollPosition
  @State private var phase = ScrollPhase.idle
  @State private var isShowingNothing = false

  private var awaitsReturn: Bool {
    TimelineScroll.awaitsReturnToNewest(showsNothing: isShowingNothing, phase: phase)
  }

  func body(content: Content) -> some View {
    content
      .onScrollPhaseChange { _, phase in self.phase = phase }
      .onScrollGeometryChange(for: Bool.self) { geometry in
        TimelineScroll.showsNothing(
          visible: geometry.visibleRect, contentHeight: geometry.contentSize.height)
      } action: { _, showsNothing in
        isShowingNothing = showsNothing
      }
      .task(id: awaitsReturn) {
        guard awaitsReturn else { return }
        try? await Task.sleep(for: Self.restBeforeReturn)
        guard !Task.isCancelled else { return }
        position.scrollTo(edge: .bottom)
      }
  }
}

private struct RunsPendingScroll: ViewModifier {
  let pending: PendingScroll?
  let run: @MainActor (PendingScroll) async -> Void
  @State private var isAtRest = true

  private var ready: PendingScroll? {
    if case .missed = pending?.step, !isAtRest { return nil }
    return pending
  }

  func body(content: Content) -> some View {
    content
      .onScrollPhaseChange { _, phase in isAtRest = phase == .idle }
      .task(id: ready) {
        if let ready { await run(ready) }
      }
  }
}

private struct TracksFrame: ViewModifier {
  let rowId: String
  let space: String
  let visibleRows: VisibleRows

  func body(content: Content) -> some View {
    let space = space
    content.onGeometryChange(for: CGRect.self) { proxy in
      proxy.frame(in: .named(space))
    } action: { frame in
      visibleRows.frames[rowId] = frame
    }
  }
}

/// One row: a message, an album, or a divider or room event.
struct ChatRowView: View {
  let row: ChatRow
  let bubbleWidth: CGFloat
  let viewModel: RoomViewModel

  var body: some View {
    selectable.modifier(JumpTargetFocus(isTarget: isJumpTarget))
  }

  private var isJumpTarget: Bool {
    guard let target = viewModel.highlightedEventId else { return false }
    return switch row {
    case .message(let model): model.message.eventId == target
    case .album(let model): model.messages.contains { $0.eventId == target }
    case .other, .notices: false
    }
  }

  @ViewBuilder private var selectable: some View {
    if viewModel.isSelectingMessages, let message = row.selectableMessage {
      SelectableRow(message: message, viewModel: viewModel) { content }
    } else {
      content
    }
  }

  @ViewBuilder private var content: some View {
    switch row {
    case .message(let model):
      MessageRow(
        message: model.message, position: model.position, isRead: model.isRead,
        bubbleWidth: bubbleWidth, viewModel: viewModel)
    case .album(let model):
      MessageRow(
        message: model.messages[model.messages.count - 1], position: model.position,
        isRead: model.isRead, bubbleWidth: bubbleWidth,
        viewModel: viewModel, album: model)
    case .other(let item):
      OtherRow(item: item)
    case .notices(let model):
      NoticesRow(model: model)
    }
  }
}

private struct JumpTargetFocus: ViewModifier {
  let isTarget: Bool
  @AccessibilityFocusState private var isFocused: Bool

  func body(content: Content) -> some View {
    content
      .accessibilityFocused($isFocused)
      .onChange(of: isTarget, initial: true) { _, isTarget in
        if isTarget { isFocused = true }
      }
  }
}

/// Room events in a row, folded as Element X and Messages fold them: a quiet capsule ("8 changes") that opens into
/// the list of events and closes again.
struct NoticesRow: View {
  let model: NoticesRowModel
  @State private var isOpen = false

  var body: some View {
    VStack(spacing: 4) {
      Button {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { isOpen.toggle() }
      } label: {
        HStack(spacing: 6) {
          Image(systemName: "info.circle")
          Text(isOpen ? localized("Hide changes") : localized("\(model.texts.count) changes"))
          Image(systemName: "chevron.down")
            .rotationEffect(.degrees(isOpen ? 180 : 0))
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(SysColors.textSecondary)
        .padding(.horizontal, RoomMetrics.capsuleInset)
        .padding(.vertical, 6)
        .background(SysColors.surface, in: Capsule())
      }
      .buttonStyle(.plain)
      .accessibilityHint(
        isOpen ? localized("Hides the room changes") : localized("Shows the room changes"))
      if isOpen {
        ForEach(Array(model.texts.enumerated()), id: \.offset) { _, text in
          Text(text)
            .textStyle(TextStyles.bodySmall)
            .foregroundStyle(SysColors.textSecondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
      }
    }
    .padding(.vertical, 6)
    .frame(maxWidth: .infinity)
  }
}

/// A day divider or a room event.
struct OtherRow: View {
  let item: TimelineItem

  var body: some View {
    switch item.kind {
    case .dayDivider(let date):
      Text(RoomViewModel.dayTitle(date))
        .textStyle(TextStyles.labelMedium)
        .foregroundStyle(SysColors.onSurface)
        .padding(.horizontal, RoomMetrics.capsuleInset)
        .padding(.vertical, 4)
        .background(SysColors.surface, in: Capsule())
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
    case .stateNotice(let text):
      Text(text)
        .textStyle(TextStyles.bodySmall)
        .foregroundStyle(SysColors.textSecondary)
        .multilineTextAlignment(.center)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
    case .call(let call):
      CallRow(call: call)
    case .readMarker:
      UnreadDivider()
    case .message, .timelineStart:
      EmptyView()
    }
  }
}

/// Shown while a chat has no message on screen and its start is not reached.
private struct TimelinePlaceholderView: View {
  let placeholder: RoomViewModel.Placeholder
  let bubbleWidth: CGFloat
  let onLoadMore: () -> Void

  var body: some View {
    switch placeholder {
    case .loading:
      TimelineSkeleton(bubbleWidth: bubbleWidth)
    case .paused:
      VStack(spacing: 12) {
        Text(localized("No messages to show yet"))
          .textStyle(TextStyles.titleMedium)
          .foregroundStyle(SysColors.onSurface)
        Text(localized("Earlier messages may still be on the server."))
          .textStyle(TextStyles.bodyMedium)
          .foregroundStyle(SysColors.textSecondary)
          .multilineTextAlignment(.center)
        Button(localized("Load earlier messages"), action: onLoadMore)
          .buttonStyle(.bordered)
      }
      .frame(maxWidth: .infinity, minHeight: 320)
      .padding(.horizontal, 24)
    }
  }
}

/// The card a chat with no message shows: a title, an optional line and what the chat offers.
private struct EmptyChatCardView: View {
  let card: EmptyChatCard

  var body: some View {
    VStack(spacing: 8) {
      Text(card.title)
        .textStyle(TextStyles.titleMedium)
        .foregroundStyle(SysColors.onSurface)
        .multilineTextAlignment(.center)
      if let description = card.description {
        Text(description)
          .textStyle(TextStyles.bodyMedium)
          .foregroundStyle(SysColors.textSecondary)
          .multilineTextAlignment(.center)
      }
      if !card.points.isEmpty {
        VStack(alignment: .leading, spacing: 6) {
          ForEach(card.points, id: \.self) { point in
            Label(point, systemImage: "checkmark.circle.fill")
              .textStyle(TextStyles.bodyMedium)
              .foregroundStyle(SysColors.textSecondary)
          }
        }
        .padding(.top, 4)
      }
    }
    .padding(16)
    .frame(maxWidth: 320)
    .background(SysColors.surface, in: RoundedRectangle(cornerRadius: 16))
    .frame(maxWidth: .infinity)
  }
}
