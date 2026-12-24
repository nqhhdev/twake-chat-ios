import DesignSystem
import Domain
import SwiftUI

extension ChatListViewModel {
  /// The rooms with something unread, the most recent first: the activity's inbox (web D57).
  public var inbox: [RoomSummary] { sections.inbox }

  /// The rooms where someone mentioned the user and it is not read yet.
  public var mentioned: [RoomSummary] { sections.mentioned }

  /// Something waits in the activity's inbox: the bell shows its badge, also without a mention.
  public var hasActivity: Bool { sections.hasActivity }

  /// The mentions not read yet, read out with the bell.
  public var mentionTotal: Int { sections.mentionTotal }

  public var followedThreads: [FollowedThread] { activity.followedThreads(in: activityRooms) }

  public var reactions: [ActivityReaction] { activity.reactions(in: activityRooms) }

  private var activityRooms: [RoomSummary]? {
    switch state {
    case .loaded: allJoinedRooms
    case .empty: []
    case .loading, .failed: nil
    }
  }

  var isAwaitingRooms: Bool { state == .loading }

  var activityWindow: ActivityStore.Window { ActivityStore.window(activityRooms ?? []) }

  func activityAppeared(_ visit: ActivityVisit) async {
    visit.isVisible = true
    let window = activityWindow
    guard visit.isLoaded else {
      guard await loadActivity(.outdated) else { return }
      visit.isLoaded = true
      visit.seenRooms = window
      await activityRoomsChanged(visit)
      return
    }
    var wanted = window.subtracting(visit.seenRooms)
    wanted.reactions.formUnion(visit.openedRooms)
    if await loadActivity(.only(wanted, followed: true)) {
      visit.seenRooms = window
      visit.openedRooms = []
    }
  }

  func activityRoomsChanged(_ visit: ActivityVisit) async {
    guard visit.isLoaded, visit.isVisible, activityRooms != nil else { return }
    let window = activityWindow
    let entering = window.subtracting(visit.seenRooms)
    if entering.isEmpty {
      visit.seenRooms = window
    } else if await loadActivity(.only(entering, followed: false)) {
      visit.seenRooms = window
    }
  }

  @discardableResult
  public func refreshActivity() async -> Bool {
    await loadActivity(.everything)
  }

  public func forgetActivity() {
    activity.clear()
  }

  private func loadActivity(_ reading: ActivityStore.Reading) async -> Bool {
    await activity.load(reading) { [weak self] in self?.activityRooms }
  }

  /// "Sender reacted 👍 to your message", as the web's activity row says it.
  public static func title(of reaction: ActivityReaction) -> String {
    localized("\(reaction.senderName) reacted \(reaction.key) to your message")
  }

  /// "Sender: text" of a followed thread's root, or "Thread" when it could not be loaded.
  public static func preview(of thread: FollowedThread) -> String {
    if let latest = thread.latestText, !latest.isEmpty {
      let line = thread.latestSenderName.map { "\($0): \(latest)" } ?? latest
      return thread.replyCount > 1 ? localized("\(thread.replyCount) replies · \(line)") : line
    }
    guard let text = thread.rootText, !text.isEmpty else { return localized("Thread") }
    guard let sender = thread.rootSenderName, !sender.isEmpty else { return text }
    return "\(sender): \(text)"
  }
}

/// Activity (web D57, D58, D318): what needs the user, opened from the bell of the chat list. Mentions first, then the
/// reactions to the user's messages, then the threads the user follows, then the inbox of every room with something unread, each with a button that marks it
/// read; the saved messages last.
struct ActivityScreen: View {
  let viewModel: ChatListViewModel
  let onSelect: (RoomSummary) -> Void
  @Environment(\.openURL) private var openURL
  @State private var visit = ActivityVisit()

  var body: some View {
    List {
      let mentioned = viewModel.mentioned
      if !mentioned.isEmpty {
        Section(localized("Mentions")) {
          ForEach(mentioned) { room in row(room, badge: "@\(room.mentionCount)") }
        }
      }
      let reactions = viewModel.reactions
      if !reactions.isEmpty {
        Section(localized("Reactions")) {
          ForEach(reactions) { reaction in reactionRow(reaction) }
        }
      }
      let followed = viewModel.followedThreads
      if !followed.isEmpty {
        Section(localized("Threads")) {
          ForEach(followed) { thread in threadRow(thread) }
        }
      }
      Section(localized("Inbox")) {
        let inbox = viewModel.inbox
        if inbox.isEmpty {
          Label(localized("You are all caught up."), systemImage: "checkmark.circle")
            .foregroundStyle(SysColors.textSecondary)
            .transition(.opacity)
        }
        ForEach(inbox) { room in
          row(room, badge: room.unreadCount > 0 ? "\(room.unreadCount)" : "•")
        }
      }
      if let saved = viewModel.saved {
        Section {
          NavigationLink {
            SavedMessagesScreen(repository: saved)
          } label: {
            Label(localized("Saved messages"), systemImage: "bookmark")
          }
        }
      }
    }
    .navigationTitle(localized("Activity"))
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        MarkAllReadButton(viewModel: viewModel, rooms: viewModel.inbox)
      }
    }
    .animation(.spring(response: 0.35, dampingFraction: 0.85), value: viewModel.inbox)
    .animation(.spring(response: 0.35, dampingFraction: 0.85), value: viewModel.followedThreads)
    .animation(.spring(response: 0.35, dampingFraction: 0.85), value: viewModel.reactions)
    .task(id: viewModel.isAwaitingRooms) { await viewModel.activityAppeared(visit) }
    .refreshable {
      await visit.pull { [viewModel] in _ = await viewModel.refreshActivity() }
    }
    .onChange(of: viewModel.activityWindow) {
      visit.start { [viewModel, visit] in await viewModel.activityRoomsChanged(visit) }
    }
    .onDisappear { visit.leave() }
  }

  /// A reaction to one of the user's messages: who and which emoji, the message, its chat. A tap opens the chat at the
  /// message, as a saved message opens.
  private func reactionRow(_ reaction: ActivityReaction) -> some View {
    Button {
      visit.openedRooms.insert(reaction.roomId)
      if let url = MatrixLink.room(idOrAlias: reaction.roomId, eventId: reaction.eventId, via: [])
        .url
      {
        openURL(url)
      }
    } label: {
      HStack(spacing: 12) {
        Text(reaction.key).font(.title2).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 3) {
          Text(ChatListViewModel.title(of: reaction)).font(.body.weight(.semibold)).lineLimit(1)
          if let text = reaction.messageText, !text.isEmpty {
            Text(text)
              .font(.subheadline)
              .foregroundStyle(SysColors.textSecondary)
              .lineLimit(2)
          }
          Text(reaction.roomName)
            .font(.caption)
            .foregroundStyle(SysColors.textSecondary)
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        Text(reaction.reactedAt, style: .relative)
          .font(.caption)
          .foregroundStyle(SysColors.textSecondary)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
    .accessibilityHint(localized("Opens the message in its chat"))
  }

  /// A followed thread: its chat and its first message. A tap opens the chat at the thread's root, whose summary
  /// opens the thread, as a saved message opens.
  private func threadRow(_ thread: FollowedThread) -> some View {
    Button {
      visit.openedRooms.insert(thread.entry.roomId)
      if let url = MatrixLink.room(
        idOrAlias: thread.entry.roomId, eventId: thread.entry.threadId, via: []
      ).url {
        openURL(url)
      }
    } label: {
      HStack(spacing: 12) {
        Image(
          systemName: thread.entry.pref == .mute
            ? "bell.slash" : "bubble.left.and.text.bubble.right"
        )
        .foregroundStyle(SysColors.primary)
        VStack(alignment: .leading, spacing: 3) {
          Text(thread.roomName).font(.body.weight(.semibold)).lineLimit(1)
          Text(ChatListViewModel.preview(of: thread))
            .font(.subheadline)
            .foregroundStyle(SysColors.textSecondary)
            .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
    .accessibilityHint(localized("Opens the thread's chat"))
  }

  private func row(_ room: RoomSummary, badge: String) -> some View {
    HStack(spacing: 12) {
      Button {
        visit.openedRooms.insert(room.id)
        onSelect(room)
      } label: {
        VStack(alignment: .leading, spacing: 3) {
          Text(room.name).font(.body.weight(.semibold)).lineLimit(1)
          Text(ChatListViewModel.preview(of: room) ?? " ")
            .font(.subheadline)
            .foregroundStyle(SysColors.textSecondary)
            .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      Text(badge)
        .font(.caption.weight(.bold))
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(SysColors.primary, in: Capsule())
      Button {
        Task { await viewModel.setUnread(false, room: room) }
      } label: {
        Image(systemName: "envelope.open")
      }
      .buttonStyle(.borderless)
      .accessibilityLabel(localized("Mark \(room.name) as read"))
    }
    .transition(.move(edge: .trailing).combined(with: .opacity))
  }
}
