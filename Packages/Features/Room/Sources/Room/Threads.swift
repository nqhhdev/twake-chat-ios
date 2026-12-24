import DesignSystem
import Domain
import SwiftUI

/// Gives the timeline of one thread of the room, by its root event id (`m.thread`).
public typealias ThreadTimeline = @MainActor (_ rootEventId: String) -> any TimelineRepository

extension RoomViewModel {
  /// Threads open from this room: it was given thread timelines and is not itself a thread.
  public var canOpenThreads: Bool { hasThreadTimelines && threadRootId == nil }

  /// The room's threads, for its Threads list.
  public func loadThreads() async -> [ThreadListEntry] { await repository.threads() }

  /// Opens a thread of the Threads list.
  public func openThread(root eventId: String) {
    guard canOpenThreads else { return }
    openedThread = makeThread(root: eventId)
  }

  /// Opens the thread started on this message, or starts one: the room pushes it as its own screen.
  public func openThread(on message: TimelineMessage) {
    guard canOpenThreads, let eventId = message.threadRootId ?? message.eventId else { return }
    focus = nil
    openedThread = makeThread(root: eventId)
  }
}

/// Follow, unfollow and mute of the thread this screen shows (web D60), kept in the account data the web reads.
extension RoomViewModel {
  /// A thread's screen, with the account's thread choices to read and write.
  public var canFollowThread: Bool { threadRootId != nil && threadPrefs != nil }

  /// The user started the thread or replied in it: they follow it unless they chose otherwise.
  var isParticipatingInThread: Bool {
    guard case .loaded(let items) = state else { return false }
    return items.contains { item in
      if case .message(let message) = item.kind { message.isOwn } else { false }
    }
  }

  /// Whether the user follows this thread, and whether it is muted (web `resolveThreadFollow`).
  public var threadFollow: ThreadFollow {
    ThreadPrefs.follow(isParticipating: isParticipatingInThread, pref: threadPref)
  }

  /// On a thread's screen, the choice the user made for it.
  func loadThreadPref() async {
    guard let threadRootId, let threadPrefs else { return }
    threadPref =
      await threadPrefs.threadPrefs()
      .first { $0.roomId == roomId && $0.threadId == threadRootId }?.pref
  }

  /// Saves the choice for this thread; it shows only once the server took it.
  public func setThreadPref(_ pref: ThreadPref) async {
    guard let threadRootId, let threadPrefs else { return }
    do {
      try await threadPrefs.setThreadPref(pref, roomId: roomId, threadId: threadRootId)
      threadPref = pref
      switch pref {
      case .follow: showToast(localized("Following this thread"))
      case .unfollow: showToast(localized("You no longer follow this thread"))
      case .mute: showToast(localized("Thread muted"))
      }
    } catch {
      errorMessage = localized("Could not update this thread.")
    }
  }
}

/// The thread screen's menu: follow or unfollow, and mute, as the web's thread header offers them.
struct ThreadFollowMenu: View {
  let viewModel: RoomViewModel

  var body: some View {
    let follow = viewModel.threadFollow
    Menu {
      if follow.isFollowing {
        Button(localized("Unfollow Thread"), systemImage: "bell.slash") { set(.unfollow) }
      } else {
        Button(localized("Follow Thread"), systemImage: "bell") { set(.follow) }
      }
      if follow.isMuted {
        Button(localized("Unmute Thread"), systemImage: "speaker.wave.2") { set(.follow) }
      } else {
        Button(localized("Mute Thread"), systemImage: "speaker.slash") { set(.mute) }
      }
    } label: {
      Image(
        systemName: follow.isMuted ? "bell.slash.fill" : follow.isFollowing ? "bell.fill" : "bell")
    }
    .accessibilityLabel(
      follow.isMuted
        ? localized("Thread muted")
        : follow.isFollowing ? localized("Following thread") : localized("Not following thread"))
  }

  private func set(_ pref: ThreadPref) {
    Task { await viewModel.setThreadPref(pref) }
  }
}

/// One room screen is one value: the room pushes a thread with `navigationDestination(item:)`.
extension RoomViewModel: Hashable {
  nonisolated public static func == (lhs: RoomViewModel, rhs: RoomViewModel) -> Bool { lhs === rhs }
  nonisolated public func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

/// Under a message that started a thread: the reply count and the latest reply, as Slack and Element show it. A tap
/// opens the thread.
struct ThreadSummaryButton: View {
  let thread: TimelineMessage.ThreadPreview
  let isOwn: Bool
  let open: () -> Void

  var body: some View {
    Button(action: open) {
      HStack(spacing: 6) {
        Image(systemName: "bubble.left.and.text.bubble.right.fill")
          .foregroundStyle(SurfaceColors.accent)
        Text(
          localized("\(thread.replyCount) replies")
        )
        .textStyle(TextStyles.labelMedium)
        .foregroundStyle(SurfaceColors.accent)
        .contentTransition(.numericText(value: Double(thread.replyCount)))
        if let latest = latestLine {
          Text(latest)
            .textStyle(TextStyles.bodySmall)
            .foregroundStyle(SurfaceColors.secondaryText)
            .lineLimit(1)
        }
        Image(systemName: "chevron.right")
          .font(.caption2.weight(.semibold))
          .foregroundStyle(SurfaceColors.secondaryText)
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
      .background(SysColors.surface, in: Capsule())
      .overlay(Capsule().strokeBorder(SysColors.primary.opacity(0.25), lineWidth: 1))
    }
    .buttonStyle(PressScaleButtonStyle())
    .padding(.leading, isOwn ? 0 : 40)
    .animation(.spring(response: 0.35, dampingFraction: 0.75), value: thread)
    .transition(
      .scale(scale: 0.6, anchor: isOwn ? .topTrailing : .topLeading).combined(with: .opacity)
    )
    .accessibilityLabel(
      localized("\(thread.replyCount) replies")
    )
    .accessibilityHint(localized("Opens the thread"))
  }

  private var latestLine: String? {
    guard let text = thread.latestText, !text.isEmpty else { return nil }
    guard let sender = thread.latestSenderName, !sender.isEmpty else { return text }
    return "\(sender): \(text)"
  }
}

/// The room's threads, as Element and Slack list them: who started each, its first line, and the latest reply. A tap
/// opens the thread over the room.
struct ThreadsListSheet: View {
  let viewModel: RoomViewModel
  let open: (String) -> Void

  @State private var threads: [ThreadListEntry]?
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      Group {
        if let threads {
          if threads.isEmpty {
            ContentUnavailableView(
              localized("No Threads"), systemImage: "bubble.left.and.text.bubble.right",
              description: Text(
                localized("Long-press a message and choose Reply in Thread to start one.")))
          } else {
            List(threads) { thread in
              Button {
                open(thread.rootEventId)
              } label: {
                row(thread)
              }
              .buttonStyle(.plain)
            }
            .listStyle(.plain)
          }
        } else {
          ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
      .animation(.easeInOut(duration: 0.25), value: threads)
      .navigationTitle(localized("Threads"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(localized("Done")) { dismiss() }
        }
      }
      .task { threads = await viewModel.loadThreads() }
    }
    .presentationDetents([.medium, .large])
    .presentationDragIndicator(.visible)
  }

  private func row(_ thread: ThreadListEntry) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack {
        Text(thread.rootSenderName).textStyle(TextStyles.labelLarge)
        Spacer()
        Text(thread.latestDate, format: .relative(presentation: .named))
          .textStyle(TextStyles.labelSmall)
          .foregroundStyle(SysColors.textSecondary)
      }
      Text(thread.rootText ?? " ")
        .textStyle(TextStyles.bodyMedium)
        .lineLimit(2)
      HStack(spacing: 6) {
        Image(systemName: "bubble.left.and.text.bubble.right.fill")
          .foregroundStyle(SysColors.primary)
        Text(
          localized("\(thread.replyCount) replies")
        )
        .foregroundStyle(SysColors.primary)
        if let latest = thread.latestText {
          Text(localized("\(thread.latestSenderName.map { "\($0): " } ?? "")\(latest)"))
            .foregroundStyle(SysColors.textSecondary)
            .lineLimit(1)
        }
      }
      .textStyle(TextStyles.labelMedium)
    }
    .padding(.vertical, 4)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }
}
